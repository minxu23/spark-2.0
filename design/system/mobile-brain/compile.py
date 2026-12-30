"""Compile offline inspector data. Input is JSON Lines from the isolated component renderer."""
import base64, gzip, json, sys, zipfile, hashlib
from pathlib import Path
p = Path(__file__).resolve().parent
source = p.parents[1]/'prototypes/移动端交互重构/Brain/Spark Brain.html'
serialize = lambda obj: json.dumps(obj, ensure_ascii=False, separators=(',',':')).encode()
contract = {'sourceSHA256': hashlib.sha256(source.read_bytes()).hexdigest(), 'unit':'logical point at default font size','devices':{}, 'colors':{}}
parts = {}
for line in Path(sys.argv[1]).read_text().splitlines():
    q = json.loads(json.loads(line.split(': ',1)[1])) if line.startswith('Step ') else json.loads(line)
    device,mode=q['form'],q['mode']
    contract['layout']=q['metrics']
    contract['devices'][device]={'canvas':q['size'],**{k:v for k,v in q['tokens'].items() if not v.startswith('#')}}
    contract['colors'][mode]={k:v for k,v in q['tokens'].items() if v.startswith('#')}
    part=parts.setdefault(device+'-'+mode, {'styles':[], 'scenes':{}})
    start=len(part['styles'])
    part['styles'].extend(q['styles'])
    for f in q['frames']:
        assert not f['issues'],f['key']
        for r in f['rows']:r['style']+=start
        part['scenes'][f['key']]=f
assert len(parts)==8
keys=list(parts['pad-light']['scenes'])
assert len(keys)==138
(p/'tokens.json').write_text(json.dumps(contract,ensure_ascii=False,indent=2,sort_keys=True)+'\n')
codes={}
with zipfile.ZipFile(p/'layouts.zip','w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
    z.write(p/'tokens.json','tokens.json')
    for label,part in parts.items():
        assert list(part['scenes'])==keys
        seen={};styles=[];indices=[]
        icons={}
        for s in part['styles']:
            key=serialize(s)
            if key not in seen:
                seen[key]=len(styles)
                styles.append(s)
            indices.append(seen[key])
        part['styles']=styles
        part['icons']=icons
        for f in part['scenes'].values():
            for r in f['rows']:
                r['style']=indices[r['style']]
                if 'icon' in r:
                    code=hashlib.sha256(r['icon'].encode()).hexdigest()[:16]
                    icons[code]=r['icon'];r['icon']=code
        b=serialize(part)
        z.writestr(label+'.json',b)
        codes[label]=base64.b64encode(gzip.compress(b,mtime=0)).decode()
        print(label,len(styles),len(icons),len(part['scenes']))
(p/'layouts.js').write_bytes(b'const tokens='+serialize(contract)+b', encoded='+serialize(codes)+b';\n')
