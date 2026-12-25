"""用批准的 Mac 原型和核对过的样例窗口检查 SwiftUI 窗口。只读参考图。"""
from pathlib import Path
import sys

from PIL import Image, ImageChops, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "design/prototypes/apple"
# 今天和书架改版后没有对应原型，参考图是核对过的样例窗口。三种今天页共用一张。
TODAY = {
    "标识": (18, 50, 128, 90), "侧栏": (10, 101, 200, 808), "顶栏": (212, 0, 1260, 58),
    "日期与标题": (260, 80, 800, 155), "继续阅读": (260, 188, 930, 274),
    "最新第一条": (260, 300, 930, 425), "最新第二条": (260, 440, 930, 520),
    "右栏推荐": (1002, 75, 1243, 260), "右栏分类": (1002, 305, 1243, 570), "右栏事件": (1002, 610, 1243, 740),
}
SCENES = {
    "今天": ("Mac新界面-今天", TODAY),
    "02-打开简报": ("Mac今日简报", {
        "导语": (398, 278, 1072, 362), "原文和判断": (398, 400, 1072, 656),
        "来源链接": (398, 664, 1072, 712), "第二节": (398, 750, 1072, 820),
    }),
    "简报已读": ("Mac新界面-今天", TODAY),
    "暂无变化": ("Mac新界面-今天", TODAY),
    "书架": ("Mac新界面-书架", {
        "标识": (18, 50, 128, 90), "侧栏": (10, 101, 200, 808), "顶栏": (212, 0, 1260, 58),
        "标题": (260, 80, 400, 125), "分类": (260, 135, 930, 172), "篇数和排序": (260, 185, 930, 215),
        "列表": (260, 226, 930, 815),
        "右栏最近打开": (985, 75, 1226, 155), "右栏推荐": (985, 193, 1226, 380), "右栏发现": (985, 420, 1226, 510),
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


# 今天页「今日简报」链接的文字宽度。没有简报时不显示。
BRIEF_LINK = {"今天": 52, "简报已读": 94, "暂无变化": 0}
# 滚动条常驻时，右栏让出 17 点。
SCROLLER = 17


def brief_error(page, native):
    bounds = mask(native.crop((800, 130, 932, 155)), "").getbbox()
    width = bounds[2] - bounds[0] if bounds else 0
    if abs(width - BRIEF_LINK[page]) > 6:
        yield f"{page} / 简报链接  文字宽度应为 {BRIEF_LINK[page]}，实际为 {width}"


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


def marks(original, box, native, target, name):
    """标记的面积比和位置偏差占比。"""
    size = (box[2] - box[0]) // 2, (box[3] - box[1]) // 2
    a, b = [mask(image.crop(region), name).resize(size, Image.Resampling.BOX)
            .point(lambda v: 255 if v >= 64 else 0) for image, region in [(original, box), (native, target)]]
    return b.histogram()[255] / max(1, a.histogram()[255]), max(missing(a, b), missing(b, a))


def compare(page, path):
    reference, regions = SCENES[page]
    original = Image.open(BASE / (reference + ".png")).convert("RGB")
    native = Image.open(path).convert("RGB")
    if native.size not in [(1260*k, 820*k) for k in (1, 2, 3)] or original.size != (1260, 820):
        raise ValueError(f"{page} 的逻辑尺寸应为 1260 × 820")
    native = native.resize(original.size, Image.Resampling.LANCZOS)
    shift = READING_SHIFT if page == "阅读" else 0
    checks = [(name, box, (box[0]+shift, box[1], box[2]+shift, box[3])) for name, box in regions.items()]
    if page in BRIEF_LINK:
        yield from brief_error(page, native)
    for name, box, target in checks:
        w, h = box[2] - box[0], box[3] - box[1]
        targets = [(target[0]+x, target[1], target[2]+x, target[3]) for x in ((0, -SCROLLER, SCROLLER) if name.startswith("右栏") else (0,))]
        ratio, mismatch = min((marks(original, box, native, place, name) for place in targets), key=lambda found: found[1])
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
        sys.exit("窗口与参考图结构不符，请核对\n" + "\n".join(failures))
    count = sum(len(SCENES[p][1]) for p, _ in variants)
    print(f"{len(variants)} 张窗口图、{count} 个区域通过检查。实拍仍需人工复核。")
