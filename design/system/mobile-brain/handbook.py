"""Generate a reviewable Markdown reference directly from the design export."""
import json
from pathlib import Path
from zipfile import ZipFile

path = Path(__file__).resolve().parent
devices = ['phone','duo','pad','fold']
with ZipFile(path/'layouts.zip') as pack:
    frames = {key:json.loads(pack.read(key+'-light.json')) for key in devices}
    tokens = json.loads(pack.read('tokens.json'))
scenes = frames['pad']['scenes']
lines = ['# Spark Brain · 开发速查表','',
'这里的数值来自原型运行后的布局树。组件表给出默认字号和样例数据下的尺寸。做弹性布局时，先确定安全区、常驻栏和两侧留白，再分配内容宽度。文字换行后重算高度。','',
'[逐组件标注](index.html) · [设计说明](开发设计说明.md) · [八套布局数据](layouts.zip) · [基础参数](tokens.json)','',
'## 不开浏览器也能查','',
'在仓库根目录运行以下命令。最后一条返回完整样式、父层相对位置、状态以及原型使用的 SVG 源码（若有）。','',
'```sh','cd design/system/mobile-brain','python3 inspect_layout.py --list','python3 inspect_layout.py today bHeadline --device fold','python3 inspect_layout.py shows modeChoice --device duo --mode dark --json','```','',
'## 组件尺寸与字排','',
'按宽 × 高、字号 / 行高 / 字重列出。单位为逻辑点，保留两位小数。斜杠末项是原型字重，原生端需按字体实际支持的字重映射。表中取第一个匹配元素。文字按钮的自然宽度随文案变化，不能作为固定宽度。横线表示该设备未渲染此选择器。','',
'| 部位 | 场景与组件 | iPhone | Duo | iPad | Fold 7 |','|---|---|---|---|---|---|']
def number(val):
    if not str(val).endswith('px'):return str(val)
    return f'{float(val[:-2]):.2f}'.rstrip('0').rstrip('.')
def field(k,scene,role):
    part=frames[k]
    for r in part['scenes'][scene]['rows']:
        if r['role']==role:
            style=part['styles'][r['style']]
            w,h=r['bounds'][2:]
            return f"{w} × {h}<br>"+' / '.join(number(style[key]) for key in ['fontSize','lineHeight','fontWeight'])
    return '—'
items=[
('主栏','today','div#main'),('导航胶囊','today','nav.nav'),('右栏','today','aside.stack'),
('日期','today','span.date'),('专注入口','today','button.link.focusEntry'),('简报标识','today','span.blabel'),
('简报主标题','today','button.bHeadline'),('说明','today','p'),('主操作','today','button.bLink'),
('段标题','today','h2'),('关注问题','today','strong'),('专注标题','focus','h1'),('专注正文','focus','p'),
('搜索输入','shelf','input#term'),('分类条','shelf','div#categories.tabs'),('资料标题','shelf','strong'),
('资料时间','shelf','span.meta.time'),('节目视图','shows','button.modeChoice'),('节目分类','shows','button.topicChoice'),
('会议年份','meet','span.eventYear'),('信息来源','feeds','strong'),('论文格式','papers','button.formatChoice'),
('论文原件','papers','button.formatJump'),('节目标题','podcast','h1'),('阅读小标题','podcast','h2'),
('正文','podcast','p'),('语言','podcast','button.link.language'),('复核判断','review','h1'),
('复盘主操作','review','button.bBtn'),('个人统计','mine','b'),('订阅搜索','subs','input#subTerm'),
('订阅说明','subs','span.subByline'),('待选数','subs','span.subWaiting')]
for label,scene,role in items:
    lines.append('| '+' | '.join([label, f'`{scene}` · `{role}`',*(field(k,scene,role) for k in devices)])+' |')
lines += ['','## 浅深配色','', '同名语义色成对切换。八位颜色最后两位是透明度。在 Android 的 ARGB 表示中需移至最前。','',
          '| 语义变量 | 浅色 | 深色 |','|---|---|---|']
for k,v in tokens['colors']['light'].items():
    lines.append(f"| `{k}` | `{v}` | `{tokens['colors']['dark'][k]}` |")
lines+=['','## 场景和操作路径','',
'从初始状态依次执行各动作。下列场景名可直接用于命令行或标注页。每个场景的明暗外观分别保存在八个设备文件中。操作含示例 ID，仅用于重放设计，业务层取当前用户有权访问的真实数据。','',
'| # | 分组 | 场景 | ID | 操作序列 |','|---:|---|---|---|---|']
for i,(key,f) in enumerate(scenes.items(),1):
    actions=' → '.join('`'+v.replace('|','&#124;')+'`' for v in f['steps']) or '初始状态'
    lines.append(f"| {i} | {f['group']} | [{f['title']}](index.html?scene={key}) | `{key}` | {actions} |")
lines+=['','原型文件指纹为 `'+tokens['sourceSHA256']+'`。']
(path/'组件与场景索引.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
