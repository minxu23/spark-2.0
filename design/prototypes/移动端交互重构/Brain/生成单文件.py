"""把当前原型打成一个可双击的本地 HTML，避免传递文件时丢失依赖。"""
from pathlib import Path
import json

root = Path(__file__).resolve().parent
def load(name):
    return (root / name).read_text(encoding='utf-8')

outer = load("对照.html")
inner = load("index.html")
for name in ("scenes.js", "watch.js", "brain.js", "single.js", "papers.js", "subscriptions.js", "subscriptionList.js"):
    src = '<script src="' + name + '"></script>'
    code = '<script>\n' + load(name) + '\n</script>'
    inner = inner.replace(src,code)
    outer = outer.replace(src,code)
for name in ("brain.css", "watch.css", "single.css", "papers.css", "subscriptions.css", "subscriptionList.css"):
    inner = inner.replace('<link rel="stylesheet" href="' + name + '">','<style>\n' + load(name) + '\n</style>')

# srcdoc 与预览外层同源。只使用父页生成的四个固定参数。
inner = inner.replace('new URLSearchParams(location.search)',"new URLSearchParams('__SPARK_PARAMS__')")
inner = inner.replace('location.protocol', 'parent.location.protocol').replace('location.origin','parent.location.origin')
assert inner.count('__SPARK_PARAMS__') == 1
encoded = json.dumps(inner,ensure_ascii=False).replace('<', r'\u003c')
outer = outer.replace('    function createPreview(key, mode) {','    const rawFrame = '+encoded+';\n    function createPreview(key, mode) {')
outer = outer.replace('frame.src = prototypeURL(key, mode, true);',"""frame.srcdoc = rawFrame.replace('__SPARK_PARAMS__', prototypeURL(key, mode, true).split('?')[1]);""")
outer = outer.replace('standalone.href = prototypeURL(device, mode, false);', """standalone.href = '?view=single&mode='+mode+'&device='+device+'&scene='+key;""")
outer = outer.replace('href="index.html?device=pad&amp;mode=light&amp;scene=today"','href="?device=pad&amp;view=single"')
assert '<script src=' not in outer and 'frame.srcdoc =' in outer
(root/'Spark Brain.html').write_text(outer,encoding='utf-8')

