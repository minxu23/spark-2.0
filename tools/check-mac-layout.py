"""用批准的 Mac 原型检查 SwiftUI 样例窗口。只读基准图。"""
from pathlib import Path
import sys

from PIL import Image, ImageChops, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "design/prototypes/apple"
SCENES = {
    "今天": ("Mac今天", {
        "标识": (18, 50, 128, 90), "侧栏": (10, 101, 200, 808),
        "顶栏": (212, 0, 1260, 60), "日期与标题": (260, 85, 1210, 150),
    }),
    "02-打开简报": ("Mac今日简报", {
        "导语": (398, 278, 1072, 362), "原文和判断": (398, 400, 1072, 656),
        "来源链接": (398, 664, 1072, 712), "第二节": (398, 750, 1072, 820),
    }),
    "简报已读": ("Mac简报已读", {"收起": (260, 152, 610, 201)}),
    "暂无变化": ("Mac暂无重要变化", {"无更新提示": (260, 150, 912, 195)}),
    "书架": ("统一书架", {
        "分类和搜索": (260, 87, 1210, 213), "列表": (260, 226, 900, 815),
        "复盘和续读": (942, 235, 1210, 510),
    }),
    "阅读": ("Mac相关阅读", {
        "篇名": (250, 145, 920, 230), "琥珀划线": (245, 565, 925, 650),
    }),
    "阅读版式": ("Mac阅读版式", {
        "版式选项": (940, 66, 1250, 792), "字号滑块": (1034, 285, 1178, 324),
        "行距滑块": (1034, 433, 1178, 478), "宽度滑块": (1034, 542, 1178, 586),
    }),
}


# 相关推荐移到文末以后，正文在侧栏以外的整个宽度里居中，比原图靠右。
READING_SHIFT = 147


# 四套主题原型的右栏依次是近期事件、继续阅读。旧图中的续读在不同位置，
# 按组件对应原图和实窗坐标，固定坐标避免自动对齐掩盖回归。
TODAY = {
    # 更新标题在原图和实窗的纵坐标、首行中心
    "今天": (423, 373, 480),
    "简报已读": (244, 224, 331),
    "暂无变化": (416, 214, 321),
}


def today_regions(page):
    old, new, first = TODAY[page]
    yield "更新标题", (260, old-16, 360, old+16), (260, new-16, 360, new+16)
    yield "更新分类", (260, old+24, 521, old+66), (260, new+24, 521, new+66)
    # 原图第二行是已移至右栏的续读项。其余可见标题仍逐项与金图比较。
    for index, offset in enumerate((97, 258, 339)):
        y = first + index*76
        yield f"更新 {index+1} 篇名", (315, old+offset-11, 565, old+offset+10), (315, y-11, 565, y+10)
    if page == "简报已读":
        yield "重读", (850, 155, 915, 200), (878, 155, 943, 200)
    if page == "暂无变化":
        yield "续读标题", (260, 200, 355, 235), (994, 357, 1089, 392)
        yield "上次留下的问题", (978, 160, 1210, 331), (992, 509, 1224, 680)
        yield "最近的复盘", (978, 355, 1210, 470), (992, 704, 1224, 819)
    else:
        yield "续读标题", (980, 160, 1075, 195), (994, 357, 1089, 392)
        yield "续读篇名", (980, 233, 1180, 287), (994, 407, 1194, 461)
        yield "续读进度", (980, 305, 1100, 332), (994, 452, 1114, 479)


def today_errors(page, native):
    # 旧图没有事件，且更新行的摘要、右侧时间已改为来源和时间副行。
    # 逐行检查文字起点、宽度和墨量，避免整栏平均后漏掉单条缺失。
    ink = mask(native, "")

    def line(label, x, y, width, minimum):
        area = ink.crop((x-8, y-10, x+width+8, y+10))
        bounds = area.getbbox()
        if (not bounds or bounds[0] > 16 or bounds[2] < width
                or abs(bounds[1] + bounds[3] - 20) > 8
                or area.histogram()[255] < minimum):
            yield f"{page} / {label}缺失或位置偏移"

    yield from line("近期事件", 998, 175, 67, 300)
    for i, width in enumerate((151, 76)):
        yield from line(f"事件 {i+1} 日期", 998, 226+i*70, 69, 130)
        yield from line(f"事件 {i+1} 内容", 998, 247+i*70, width, 130)
    yield from line("续读篇名", 998, 422, 169, 450)
    yield from line("续读篇名第二行", 998, 444, 41, 100)
    yield from line("续读进度", 998, 465, 106, 150)
    _, top, first = TODAY[page]
    yield from line("更多分类", 475, top+46, 27, 55)
    # 续读项已在右栏展示，列表去重后样例共五条。
    for i, (title, detail) in enumerate([(194, 138), (204, 74), (191, 147), (149, 178), (193, 113)]):
        y = first + i*76
        yield from line(f"更新 {i+1} 分类", 273, y+9, 23, 45)
        yield from line(f"更新 {i+1} 标题", 321, y, title, 500)
        yield from line(f"更新 {i+1} 来源和时间", 321, y+21, detail, 100)


def mask(image, name):
    # 略去底色与抗锯齿边缘。划线和滑块只看对应色带，避免正文或刻度误通过。
    r, _, b = image.split()
    if name == "琥珀划线":
        return ImageChops.subtract(r, b).point(lambda v: 255 if v > 42 else 0)
    if name.endswith("滑块"):
        return ImageChops.subtract(b, r).point(lambda v: 255 if v > 78 else 0)
    return image.convert("L").point(lambda v: 255 if v < 150 else 0)


def missing(a, b):
    # 两个渲染器的字幅及基线存在差异，按 2 点采样，允许约 8 点局部偏移。
    expanded = b.filter(ImageFilter.MaxFilter(9))
    return ImageChops.subtract(a, expanded).histogram()[255] / max(1, a.histogram()[255])


def compare(page, path):
    reference, regions = SCENES[page]
    original = Image.open(BASE / (reference + ".png")).convert("RGB")
    native = Image.open(path).convert("RGB")
    if native.size not in [(1260*k, 820*k) for k in (1, 2, 3)] or original.size != (1260, 820):
        raise ValueError(f"{page} 的逻辑尺寸应为 1260 × 820")
    native = native.resize(original.size, Image.Resampling.LANCZOS)
    if page == "今天":
        # 方案 B 的首卡是暗底白字。逐行验证圆点、主题、正文和卡片上下边缘。
        gray = native.convert("L")
        for index, center in enumerate((199, 238, 277), 1):
            for label, left, right, count in [("圆点", 279, 296, 3), ("主题", 296, 363, 65), ("内容", 380, 560, 120)]:
                box = gray.crop((left, center - 14, right, center + 14))
                if sum(box.histogram()[190:]) < count:
                    yield f"今天 / 第 {index} 条{label}缺失或位置偏移"
        for x in (275, 890, 920):
            for y, inside in [(158, False), (186, True), (324, True), (349, False)]:
                if (gray.getpixel((x, y)) < 180) != inside:
                    yield f"今天 / 晨报边界异常 ({x}, {y})"
    shift = READING_SHIFT if page == "阅读" else 0
    checks = [(name, box, (box[0]+shift, box[1], box[2]+shift, box[3])) for name, box in regions.items()]
    if page in TODAY:
        yield from today_errors(page, native)
        checks.extend(today_regions(page))
    for name, box, target in checks:
        w, h = box[2] - box[0], box[3] - box[1]
        a, b = [mask(image.crop(region), name).resize((w//2, h//2), Image.Resampling.BOX)
                .point(lambda v: 255 if v >= 64 else 0) for image, region in [(original, box), (native, target)]]
        if name.endswith("滑块") or name == "琥珀划线":
            # 按连续色带的纵向范围量位置与高度，忽略文字抗锯齿和按钮上的蓝色字。
            def band(image):
                area = mask(image, name)
                rows = [area.crop((0, y, w, y+1)).histogram()[255] for y in range(h)]
                strong = [y for y, count in enumerate(rows) if count >= max(4, max(rows) * 0.45)]
                return (strong[0], strong[-1]) if strong else None
            expected, measured = band(original.crop(box)), band(native.crop(target))
            if not expected or not measured or max(abs(i-j) for i, j in zip(expected, measured)) > 3:
                yield f"{page} / {name}  色带上下边缘相对位置应为 {expected}，实际为 {measured}"
        ratio = b.histogram()[255] / max(1, a.histogram()[255])
        mismatch = max(missing(a, b), missing(b, a))
        if not 0.5 <= ratio <= 2 or mismatch > 0.25:
            yield f"{page} / {name}  标记面积比 {ratio:.2f}  位置偏差占比 {mismatch:.0%}"


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    variants = [(page, "") for page in SCENES] + [
        (page, "自选-") for page in ("今天", "书架", "阅读", "阅读版式", "02-打开简报")
    ]
    failures = [prefix + error for page, prefix in variants
                for error in compare(page, folder / (prefix + page + ".png"))]
    if failures:
        sys.exit("窗口与原型结构不符，请核对\n" + "\n".join(failures))
    count = sum(len(SCENES[p][1]) for p, _ in variants)
    count += sum(1 for p, _ in variants if p in TODAY for _ in today_regions(p))
    print(f"{len(variants)} 张窗口图、{count} 个金图区域通过检查。实拍仍需人工复核。")
