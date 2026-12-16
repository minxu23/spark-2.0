"""并排检查分类原型与同尺寸原生窗口，左侧为原型。"""
from pathlib import Path
from PIL import Image, ImageChops, ImageStat
import sys
root=Path(__file__).resolve().parents[1]/'.local/review'
captures=Path(sys.argv[1]) if len(sys.argv)>1 else root/'shelves'
for key in [f'{w}{k}' for w in [1440,1260,1024] for k in ['会议','播客','信息','论文']]+['单场会议','单档节目','节目目录','会议往届','论文紧凑']:
    ref=Image.open(root/(('提案' if key[0].isdigit() or key=='论文紧凑' else '')+key+'.png')).convert('RGB')
    n=Image.open(captures/('原生'+key+'.png')).convert('RGB')
    w,h=ref.size
    assert n.size in [(k*w,k*h) for k in (1,2,3)],(key,n.size,ref.size)
    n=n.resize(ref.size,Image.Resampling.LANCZOS)
    out=Image.new('RGB',(w*2+12,h),'#D9D7D2')
    out.paste(ref);out.paste(n,(w+12,0))
    out.save(captures/('对照'+key+'.png'))
    diff=ImageChops.difference(ref,n)
    print(key,*[round(sum(ImageStat.Stat(diff.crop(box)).mean)/3,2) for box in [(0,0,w,212),(210,212,w,h)]])
