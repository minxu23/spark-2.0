"""Check a 1x/2x/3x window capture against a same-size design reference."""
from argparse import ArgumentParser
from pathlib import Path
from PIL import Image, ImageChops, ImageOps

parser = ArgumentParser(description=__doc__)
parser.add_argument("reference", type=Path)
parser.add_argument("capture", type=Path)
parser.add_argument("--morning", action="store_true", help="检查宽屏 Mac 晨报的关键局部")
args = parser.parse_args()
ref, actual = [Image.open(p).convert("RGB") for p in (args.reference, args.capture)]
w, h = ref.size
if not any(actual.size == (w*k, h*k) for k in (1,2,3)):
    parser.error("窗口尺寸不一致。请按相同逻辑尺寸截取，不含阴影。")
if args.morning and (w <= 1170 or h < 720):
    parser.error("局部检查仅适用于宽屏 Mac 晨报")
actual = actual.resize(ref.size, Image.Resampling.LANCZOS)
diff = ImageChops.difference(ref, actual)
out = Path(__file__).resolve().parents[1] / ".local/review"
out.mkdir(parents=True, exist_ok=True)
pair = Image.new("RGB", (2*w+12,h), "#cbd6d0")
pair.paste(ref);pair.paste(actual,(w+12,0))
pair.save(out / "原型与实拍.png")
r,g,b = diff.split()
peak = ImageChops.lighter(r,ImageChops.lighter(g,b))
ImageOps.colorize(peak, "#112425", "#ffb463").save(out / "差异.png")
regions = {"全窗":(0,0,w,h)}
if args.morning:
    regions.update({"双星":(23,57,49,84),"字标":(56,55,126,86),
                    "导航图形":(22,110,45,227),"侧栏":(0,45,212,h),
                    "工具栏左端":(212,0,353,60),"工具栏右端":(w-112,0,w,60),
                    "内容":(212,60,w,h)})
flagged = []
for label,box in regions.items():
    histogram = peak.crop(box).histogram()
    ratio = sum(histogram[33:])/sum(histogram)
    print(f"{label}   {ratio:.2%}")
    if ratio > .01:
        flagged.append(label)
if flagged:
    raise SystemExit("请人工核对  " + "、".join(flagged))
