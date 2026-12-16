"""Export shared Apple assets or check that the checked-in files are current."""
import json
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
system = root / "design/system"
spec = json.loads((system / "spark.js").read_text().split("=", 1)[1].strip().removesuffix(";"))
errors = []

def emit(path, source):
    if "--write" in sys.argv:
        path.parent.mkdir(exist_ok=True)
        path.write_text(source)
    elif not path.is_file() or path.read_text() != source:
        errors.append(str(path.relative_to(root)))

css = "/* 由 tools/design.py 生成 */\n"
for selector, group in [(":root", "layout"), ("body", "light"), ("body.dark", "dark"),
                        ("body[data-theme=green]", "green"), ("body.dark[data-theme=green]", "greenDark")]:
    unit = "px" if group == "layout" else ""
    css += selector + " {\n"
    for key, value in spec[group].items():
        css += f"  --{key}: {value}{unit};\n"
    css += "}\n"
emit(system / "tokens.css", css)
for name, path in spec["paths"].items():
    paint = 'fill="black"' if name == "spark" else (
        f'fill="none" stroke="black" stroke-width="{spec["stroke"]}" '
        'stroke-linecap="round" stroke-linejoin="round"')
    emit(system / "icons" / (name + ".svg"),
         f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" {paint}><path d="{path}"/></svg>\n')
emit(root / "clients/apple/macOS/Sources/SparkMac/SparkGlyphs.json",
     json.dumps(spec["paths"], ensure_ascii=False, indent=2) + "\n")
if errors:
    sys.exit("设计资源过期，请核对后运行 python3 tools/design.py --write\n" + "\n".join(errors))
print(len(spec["paths"]), "枚矢量图形及蓝绿主题浅深色已核对")
