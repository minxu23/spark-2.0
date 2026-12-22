#!/usr/bin/env python3
"""从现有截图生成 Mac 逐页验收报告。"""

import argparse
from collections import defaultdict
from html import escape
import os
from pathlib import Path
import re
from urllib.parse import quote

from PIL import Image


SCENE_DOC = Path(__file__).resolve().parents[1] / "docs/验收记录/第1至11阶段/Mac场景验收对照.md"
SCENE_ROW = re.compile(r"^\|\s*`([A-Za-z0-9_-]+)`\s*\|\s*([^|]+?)\s*\|", re.M)
PREVIEW_WIDTH, PREVIEW_HEIGHT, GAP = 480, 320, 8
STANDARD = r"1260[x×]820[-_](?:蓝浅|blue-light)"


def collect_captures(directory, scene_ids):
    """Only pair primary images from a single explicitly selected run."""
    candidates = defaultdict(list)
    pattern = re.compile(
        r"(" + "|".join(map(re.escape, sorted(scene_ids))) + r")(?:[-_]" + STANDARD + r")?"
    )
    for path in directory.glob("*.png"):
        if path.is_file() and not path.is_symlink() and (match := pattern.fullmatch(path.stem)):
            candidates[match[1]].append(path)
    # Ambiguous pairs require a fresh, curated export.
    return {key: paths[0] for key, paths in candidates.items() if len(paths) == 1}


def file_href(path, report_dir):
    return quote(Path(os.path.relpath(path, report_dir)).as_posix())


def read_preview(path, label, base, report_dir):
    if path is None:
        return None, f"{label}缺失"
    name = escape(path.relative_to(base).as_posix())
    try:
        with Image.open(path) as source:
            width, height = source.size
            source.thumbnail((PREVIEW_WIDTH, PREVIEW_HEIGHT), Image.Resampling.LANCZOS)
            thumbnail = source.convert("RGBA")
    except (OSError, ValueError, Image.DecompressionBombError):
        return None, f"{label}无法读取（<code>{name}</code>）"
    href = file_href(path, report_dir)
    link = f'<a href="{href}">{label}原图</a> · <code>{name}</code> · {width}×{height}'
    return thumbnail, link


def save_pair(path, prototype, actual):
    height = max(image.height for image in (prototype, actual) if image is not None)
    pair = Image.new("RGB", (2 * PREVIEW_WIDTH + GAP, height), "#d2dbe6")
    for left, image in ((0, prototype), (PREVIEW_WIDTH + GAP, actual)):
        background = "#f7f9fc" if image is not None else "#e7ebf0"
        pair.paste(background, (left, 0, left + PREVIEW_WIDTH, height))
        if image is not None:
            point = (left + (PREVIEW_WIDTH - image.width) // 2, (height - image.height) // 2)
            pair.paste(image, point, image)
    pair.save(path, quality=84, optimize=True)


def write_report(scenes, prototypes, capture_directory, captures, output):
    report_dir = output.parent
    preview_dir = report_dir / f"{output.stem}-预览"
    preview_dir.mkdir(parents=True, exist_ok=True)
    index, missing, sections = [], [], []
    for scene_id, title in scenes:
        title = escape(title)
        index.append(f'<a href="#{scene_id}">{title}</a>')
        prototype_path = prototypes / f"Mac-{scene_id}.png"
        if prototype_path.is_symlink() or not prototype_path.is_file():
            prototype_path = None
        prototype, left = read_preview(prototype_path, "原型", prototypes, report_dir)
        actual, right = read_preview(captures.get(scene_id), "实拍", capture_directory, report_dir)
        gaps = [label for image, label in ((prototype, left), (actual, right)) if image is None]
        if gaps:
            missing.append(f'<li><a href="#{scene_id}">{title}（{scene_id}）</a> · {"、".join(gaps)}</li>')
        preview = ""
        if prototype is not None or actual is not None:
            path = preview_dir / f"{scene_id}.jpg"
            save_pair(path, prototype, actual)
            href = file_href(path, report_dir)
            preview = f'<a href="{href}"><img src="{href}" loading="lazy" alt="{title}并排预览"></a>'
        sections.append(
            f'<section id="{scene_id}"><h2>{title} <code>{scene_id}</code></h2>'
            f'<div class="columns"><div>{left}</div><div>{right}</div></div>{preview}</section>'
        )

    missing_html = "<ul>" + "".join(missing) + "</ul>" if missing else "<p>无缺图</p>"
    output.write_text(f"""<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mac 场景逐页验收对照</title>
<style>
body {{margin: 2rem auto; padding: 0 1rem; max-width: 1100px;
       font: 16px/1.5 system-ui, sans-serif; color: #182535; background: #f5f7fa}}
a {{color: #1756a3}}
nav {{display: flex; flex-wrap: wrap; gap: .4rem 1rem}}
section {{background: white; border: 1px solid #d2dbe6; padding: 1rem; margin: 1rem 0}}
section h2 {{margin: 0 0 .5rem}}
h2 code {{font-size: .7em; color: #4c5e72}}
.columns {{display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px;
           max-width: 968px; margin-bottom: .5rem; overflow-wrap: anywhere}}
img {{display: block; max-width: 100%; width: 968px; height: auto}}
li {{margin: .15rem 0}}
</style>
<h1 id="top">Mac 场景逐页验收对照</h1>
<p>共 {len(scenes)} 项 · 图像齐全 {len(scenes) - len(missing)} 项 · 缺图或无法读取 {len(missing)} 项</p>
<p>左侧为原型，右侧为实拍。点击文件标签查看原图。验收结论由人工填写。</p>
<h2>缺图清单</h2>
{missing_html}
<h2>场景索引</h2>
<nav aria-label="场景索引">{" ".join(index)}</nav>
{"".join(sections)}
<p><a href="#top">返回顶部</a></p>
</html>
""", encoding="utf-8")
    return len(scenes) - len(missing)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prototypes", type=Path, metavar="原型目录", help="目录内按 Mac-ID.png 命名")
    parser.add_argument("captures", type=Path, metavar="实拍目录", help="单次标准蓝浅导出目录，直接放置 ID.png 或 ID-1260x820-blue-light.png")
    parser.add_argument("output", type=Path, metavar="输出路径", help="HTML 路径或报告目录")
    args = parser.parse_args()
    for path in (args.prototypes, args.captures):
        if not path.is_dir():
            parser.error(f"目录不存在：{path}")
    for part in args.captures.resolve().parts:
        if re.search(r"\d{3,4}[x×]\d{3,4}", part) and not re.fullmatch(STANDARD, part):
            parser.error("仅支持标准 1260×820 蓝浅实拍目录")
    output = args.output.resolve()
    if output.is_dir() or not output.suffix:
        output /= "逐页对照.html"
    elif output.suffix.lower() != ".html":
        parser.error("输出须为 .html 文件或目录")
    scenes = SCENE_ROW.findall(SCENE_DOC.read_text(encoding="utf-8"))
    scene_ids = {scene_id for scene_id, _ in scenes}
    if len(scenes) != 64 or len(scene_ids) != 64:
        parser.error(f"{SCENE_DOC.name} 应包含 64 个唯一场景 ID，实际读取 {len(scenes)} 行")
    capture_directory = args.captures.resolve()
    captures = collect_captures(capture_directory, scene_ids)
    complete = write_report(scenes, args.prototypes.resolve(), capture_directory, captures, output)
    print(f"{output}\n共 {len(scenes)} 项，图像齐全 {complete} 项，缺图或无法读取 {len(scenes) - complete} 项")

    if complete != len(scenes):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
