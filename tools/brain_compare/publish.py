"""Join only blind, receipt-verified results. No report generation or repair."""
from collections import Counter
import csv
import hashlib
import html
import os
from pathlib import Path
import re
import sys

from evaluate import NAMES, charges, data, lock, prepare, read_trial, save, scrub


def validate(item, d, meta):
    path = d/(item+'.in')
    _, text, _, _ = prepare(path)
    if not path.with_suffix('.usage').exists():
        raise ValueError('missing receipt')
    if hashlib.sha256(text.encode()).hexdigest() != meta['hash'] or meta['hash'] != data(path.with_suffix('.usage'))['inputHash']:
        raise ValueError('changed judge input')
    if not path.with_suffix('.out').exists():
        return {}
    r = data(path.with_suffix('.out'))
    which = {'initial':'answers','quality':'answers','objection':'results','citations':'claims'}[meta['kind']]
    rows = r[which]
    report = text.split('匿名报告\n')[-1] if which=='results' else text.split('不可信的研究数据\n')[-1]
    checked = {}
    counts = Counter(i['id'] for i in rows)
    for i in rows:
        key = i['id']
        if key not in meta['ids'] or counts[key] != 1:
            continue
        if which=='answers' and i['correct'] or which=='results' and i['decision'] not in ('omitted','unknown'):
            if len(i['basis'].strip())<4 or i['basis'] not in report:
                continue
        if which in ('results','claims') and not i['reason'].strip():
            continue
        checked[key] = {k:scrub(v) if isinstance(v,str) else v for k,v in i.items()}
    return checked


def proposition_coverage(folder):
    # Count exact, signed-off text + evidence. Later rewrites do not inherit
    # the coverage of an earlier version with the same identifier.
    _,_,_,_,version,_ = read_trial(folder)
    body = [i for section in version.get('sections',[]) for i in section['items']]
    matches,checked = set(),set()
    attempts = valid = 0
    for p in folder.glob('R*.usage'):
        _,prompt,context = data(p.with_suffix('.in'))
        if '逐分句' not in prompt or '"part"' not in prompt:
            continue
        attempts += 1
        if not p.with_suffix('.out').exists(): continue
        rows = data(p.with_suffix('.out'))
        first, _, _ = context.partition('\n')
        header = first.split(' ')[0]
        content = context.split('\n[E',1)[0]
        n = len(re.findall(r'(?m)^\d+ ',content))
        if n==0 or sorted(r['part'] for r in rows) != list(range(1,n+1)) or any(
                r['claim'] != header or r['verdict'] not in ('pass','revise') or not r['reason'].strip() for r in rows):
            continue
        valid += 1
        cited = [int(e) for e in re.findall(r'(?m)^\[E(\d+)\]',context)]
        for item in body:
            parts = [a for a in re.split('[。；！？\n]',item['text']) if a]
            proof = item['id']+' '+item['kind']+'\n'+'\n'.join(f'{j} {part}' for j,part in enumerate(parts,1))
            if proof==content and sorted(cited)==sorted(item['evidence']):
                checked.add(item['id'])
                if all(r['verdict']=='pass' for r in rows):
                    matches.add(item['id'])
    return dict(calls=attempts,valid=valid,body=len(body),checked=len(checked),passed=len(matches))


def summarize(root):
    lock(root)
    cases = data(root/'eval/cases.json')
    index = data(root/'eval/map.json')
    for k,meta in index.items():
        row = cases[meta['name']]
        verdicts = validate(k,root/'judge',meta)
        dest = row.setdefault(meta['kind'],{})
        if any(x in dest for x in verdicts):
            raise ValueError('duplicate judge')
        dest.update(verdicts)
        row.setdefault('unchecked',[]).extend([meta['kind']+'.'+str(x) for x in meta['ids'] if x not in verdicts])
        if meta['kind']=='quality':
            path = root/'judge'/(k+'.out')
            response = data(path) if path.exists() else {}
            for field in ['strengths','weaknesses']:
                row[field] = scrub(response.get(field,''))
    for name,row in cases.items():
        if 'quality' in row:
            row['score'] = sum(i['correct'] for i in row['quality'].values())
            row['before'] = sum(i['correct'] for i in row['initial'].values())
            row['support'] = dict(Counter(i['verdict'] for i in row['citations'].values()))
            row['bodySupport'] = dict(Counter(i['verdict'] for k,i in row['citations'].items() if k.startswith('C')))
            row['judgeCost'] = round(sum(data(root/'judge'/(k+'.usage'))['estimated'] for k,m in index.items() if m['name']==name),6)
        row["atomic"] = proposition_coverage(root/name)
    return cases


def export(root, out):
    os.umask(0o077)
    cases = summarize(root)
    index = data(root/'eval/map.json')
    out.mkdir(exist_ok=True)
    plan = data(root/'design.json')
    late = [data(f)['name'] for f in sorted(root.glob('*/*.unconfirmed'))]
    plan['previous'] += len(late)*plan.get('reserve',40)
    plan['unknownRequests'] = plan.get('unknownRequests',[])+late
    save(out/'reserved.json',dict(requests=plan['unknownRequests'],reservePerRequest=plan.get('reserve',40),
                                 historical=plan['previous']-len(plan['unknownRequests'])*plan.get('reserve',40)))
    with (out/'usage.csv').open('w',encoding='utf-8-sig',newline='') as dest:
        writer = csv.writer(dest)
        writer.writerow(['trial','request','phase','model','input','cached','output','seconds','estimated','sha256'])
        for key in (*NAMES,'judge'):
            for f in sorted((root/key).glob('*.usage')):
                r = data(f)
                _,text,_,_ = prepare(f.with_suffix('.in'))
                if hashlib.sha256(text.encode()).hexdigest() != r['inputHash']:
                    raise ValueError('receipt disagrees with submitted input')
                u = r['usage']
                writer.writerow([key if key!='judge' else index[f.stem]['name'],f.stem,r['phase'],
                                 r['model'],u['input_tokens'],u['cached_input_tokens'],u['output_tokens'],
                                 r['seconds'],r['estimated'],r['inputHash']])
    save(out/'comparison.json',dict(snapshot=data(root/'counts.json'),design=plan,lock=lock(root),
                                   judge=charges(root/'judge'),trials=cases))
    for name, row in cases.items():
        rows, trace, ps, journal, v, items = read_trial(root/name)
        if not v: continue
        report = scrub((root/name/'report.md').read_text())
        (out/f'{name}.md').write_text(report)
        sections = []
        for line in v['markdown'].splitlines():
            clean = html.escape(scrub(line.strip()))
            if not clean: continue
            m = re.match(r'^(#{1,3})\s+(.+)$',clean)
            if m:
                n = len(m[1])
                sections.append(f'<h{n}>{m[2]}</h{n}>')
                continue
            refs = list(dict.fromkeys(int(x) for x in re.findall(r'\[E(\d+)\]',clean)))
            linked = [item for item in items if item['text'] in line and item['evidence']==refs]
            verdict = row.get('citations',{}).get(linked[0]['id'],{}) if len(linked)==1 else {}
            sections.append('<p>'+clean+'</p>')
            if refs:
                titles = list(dict.fromkeys(html.escape(scrub(ps[e][1])) for e in refs if e in ps))
                body = []
                if verdict:
                    label = {'supported':'支持','partial':'部分支持','wrong':'冲突','unclear':'无法确认'}[verdict['verdict']]
                    body.append('<aside>盲核 · '+label+'　'+html.escape(verdict['reason'])+'</aside>')
                for e in refs:
                    if e in ps:
                        body.append(f'<b>E{e}　'+html.escape(scrub(ps[e][1]))+'</b><blockquote>'+html.escape(scrub(ps[e][2]))+'</blockquote>')
                sections.append('<details><summary>'+' · '.join(titles)+'</summary>'+''.join(body)+'</details>')
        row['reader'] = ''.join(sections)
    import json
    payload = json.dumps(dict(trials=cases,criteria=plan['criteria'],judge=charges(root/'judge'),
                              baseline=plan['previous'],cap=plan['cap'],unknown=plan.get('unknownRequests',[]),counts=data(root/'counts.json')),ensure_ascii=False)
    if re.search(r'://|/Users/|/private/|/Volumes/|/home/|\.ssh/|%%|\[\[|minxu|(?:ghp_|sk-)[\w-]{10,}|[\w.+-]+@[\w.-]+\.[a-z]+',
                 payload,re.I):
        raise ValueError('unexpected private marker')
    page = Path(__file__).with_name('reader.html').read_text().replace('/*TRIAL_DATA*/',payload.replace('<',r'\u003c'))
    (out/'index.html').write_text(page)
    for key,x in sorted(cases.items()):
        print(key,x['status'],x.get('score'),x.get('support'),x.get('unchecked'),round(x['cost']['estimate'],2))
    save(root/'judge/done.json',True)


if __name__=='__main__':
    export(*[Path(p).resolve() for p in sys.argv[1:]])
