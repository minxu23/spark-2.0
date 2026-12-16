"""用批准的 Mac 原型检查 SwiftUI 样例窗口。只读基准图。"""
from pathlib import Path
import sys

from PIL import Image, ImageChops, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "design/prototypes/apple"
SCENES = {
    "今天": ("Mac今天", {
        "标识": (18, 50, 128, 90), "侧栏": (10, 101, 200, 808),
        "顶栏": (212, 0, 1260, 60), "简报标题": (260, 194, 900, 248),
        "第二条": (260, 294, 900, 327), "第三条": (260, 335, 900, 365),
        "更新列表": (260, 400, 910, 815), "续读和复盘": (968, 160, 1210, 495),
    }),
    "02-打开简报": ("Mac今日简报", {
        "导语": (398, 278, 1072, 362), "原文和判断": (398, 400, 1072, 656),
        "来源链接": (398, 664, 1072, 712), "第二节": (398, 750, 1072, 820),
    }),
    "简报已读": ("Mac简报已读", {"收起和重读": (260, 152, 912, 309)}),
    "暂无变化": ("Mac暂无重要变化", {"主栏续读": (260, 150, 912, 380)}),
    "书架": ("统一书架", {
        "分类和搜索": (260, 87, 1210, 213), "列表": (260, 226, 900, 815),
        "复盘和续读": (942, 235, 1210, 510),
    }),
    "阅读": ("Mac相关阅读", {
        "篇名": (250, 145, 920, 230), "相关阅读": (978, 100, 1240, 552),
        "琥珀划线": (245, 565, 925, 650),
    }),
    "阅读版式": ("Mac阅读版式", {
        "版式选项": (940, 66, 1250, 792), "字号滑块": (1034, 285, 1178, 324),
        "行距滑块": (1034, 433, 1178, 478), "宽度滑块": (1034, 542, 1178, 586),
    }),
}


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
    for name, box in regions.items():
        w, h = box[2] - box[0], box[3] - box[1]
        a, b = [mask(image.crop(box), name).resize((w//2, h//2), Image.Resampling.BOX)
                .point(lambda v: 255 if v >= 64 else 0) for image in (original, native)]
        if name.endswith("滑块") or name == "琥珀划线":
            # 按连续色带的纵向范围量位置与高度，忽略文字抗锯齿和按钮上的蓝色字。
            def band(image):
                area = mask(image.crop(box), name)
                rows = [area.crop((0, y, w, y+1)).histogram()[255] for y in range(h)]
                strong = [y for y, count in enumerate(rows) if count >= max(4, max(rows) * 0.45)]
                return (strong[0], strong[-1]) if strong else None
            expected, measured = band(original), band(native)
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
    print(f"{len(variants)} 张窗口图、{sum(len(SCENES[p][1]) for p, _ in variants)} 个区域通过检查。实拍仍需人工复核。")
