"""Lock six trials before joining historical controls. No model invocation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import re
import sys
import unicodedata
from difflib import SequenceMatcher

from broker import NAMES, data, save, prepare, estimate
from privacy import scrub
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from replay_research import order_by_evidence, replay


def lock(root):
    hashes = {}
    for name in NAMES:
        d = root/name
        if (d/'done.json').exists() == (d/'failure.json').exists():
            raise ValueError('trials still open or ambiguous')
        if list(d.glob('*.pending')):
            raise ValueError('unreconciled')
        if (d/'done.json').exists() and data(d/'done.json') is not True:
            raise ValueError('invalid trial marker')
        for request in d.glob('*.in'):
            if not request.with_suffix('.usage').exists() and not request.with_suffix('.failed').exists():
                raise ValueError('unresolved trial input')
        for output in d.glob('*.out'):
            if not output.with_suffix('.usage').is_file():
                raise ValueError('response without receipt')
        for receipt in d.glob('*.usage'):
            if not receipt.with_suffix('.in').is_file():
                raise ValueError('orphan receipt')
            _,text,_,_ = prepare(receipt.with_suffix('.in'))
            if hashlib.sha256(text.encode()).hexdigest() != data(receipt)['inputHash']:
                raise ValueError('changed research request')
        for p in sorted(d.iterdir()):
            if p.is_file():
                hashes[f'{name}/{p.name}'] = hashlib.sha256(p.read_bytes()).hexdigest()
    for key in ('design.json','counts.json','indexed.json','allowed.json'):
        hashes[key] = hashlib.sha256((root/key).read_bytes()).hexdigest()
    path = root/'eval'/'lock.json'
    path.parent.mkdir(exist_ok=True)
    if not path.exists():
        save(path, hashes)
    if hashes != data(path):
        raise ValueError('trial changed after lock')
    return hashlib.sha256(path.read_bytes()).hexdigest()


def controls(history, root):
    v = history/'v44-49/v49'
    replay(v, history)
    mapping = data(history/'v42-migration/library-mapped.json')
    prior = data(history/'v32/selection/rows.json')
    docs = {}
    for i, t in enumerate(data(history/'v35/recall.json'), 1):
        row, = [d for d in prior if d['title'] == t['title']]
        docs['R'+str(i)] = 'local:'+mapping[row['id'].removeprefix('local:')]
    windows = [(r['id'], w['text']) for r in data(v/'selection/rows.json') for w in r['windows']]
    old = order_by_evidence(windows, [data(v/f'recheck/R{i}.in')[2] for i in range(1,6)])
    witnesses = {'X': old[48], 'Y': old[66]}
    allowed = set(data(root/'indexed.json')) & {'local:'+k for k in data(v/'allowed.json')}
    if any(key not in allowed or not 1 <= len(text) <= 1600 for key,text in witnesses.values()):
        raise ValueError('witness not cleared')
    return docs, witnesses


def digest(text):
    b = text.encode()
    return hashlib.sha256(b'7:passage'+str(len(b)).encode()+b':'+b).hexdigest()


def recover(p, text):
    i, n = p['offset'], p['length']
    if i < 0 or n < 1:
        raise ValueError('invalid window')
    if digest(text[i:i+n]) == p['digest']:
        return text[i:i+n]
    # Swift offsets count extended grapheme clusters.
    import regex
    raw = ''.join(regex.findall(r'\X',text)[i:i+n])
    if digest(raw) != p['digest']:
        raise ValueError('wrong passage')
    return raw


def read_trial(d):
    rows = data(d/'rows.json') if (d/'rows.json').exists() else []
    trace = data(d/'trace.json') if (d/'trace.json').exists() else {}
    passages = {}
    for p in trace.get('windows',[]):
        if min(p['id'],p['source'],p['paragraph']) < 1 or p['id'] in passages:
            raise ValueError('window numbering')
        row = rows[p['source']-1]
        text = recover(p, row['windows'][p['paragraph']-1]['text'])
        passages[p['id']] = (row['id'], row['title'], text)
    journal = data(d/'versions.json') if (d/'done.json').exists() else {}
    version = (journal.get('versions') or [{}])[-1]
    items = [i for s in version.get('sections',[]) for i in s['items']] + version.get('lead',[])
    if len(set(i['id'] for i in items)) != len(items):
        raise ValueError('duplicate claims')
    for item in items:
        if not set(item['evidence']) <= passages.keys():
            raise ValueError('invalid citation')
    if (d/'done.json').exists():
        if not version or not items or not version.get('markdown') or version['status'] != data(d/'status.json') or version['markdown'] != (d/'report.md').read_text().split('\n\n## 引用索引\n')[0]:
            raise ValueError('inconsistent publication')
    return rows, trace, passages, journal, version, items


def normalized(s):
    return ''.join(c for c in unicodedata.normalize('NFKC',s).lower() if c.isalnum())


def overlap(a,b):
    a,b = map(normalized,(a,b))
    return SequenceMatcher(None,a,b,autojunk=False).find_longest_match().size


def stats(d, indexed, docs, witnesses):
    rows, trace, ps, journal, v, items = read_trial(d)
    rounds = data(d/'rounds.json') if (d/'rounds.json').exists() else []
    hits = {i for r in rounds for lane in r['routes'] for i in lane}
    shown = {i for r in rounds for i in r['candidates']}
    selected = {r['id'] for r in rows}
    cited = {e for i in items for e in i['evidence']}
    cited_docs = {ps[e][0] for e in cited}
    if not selected <= indexed:
        raise ValueError('unapproved source')
    route_file = d.parent/'eval'/('routes-'+d.name+'.json')
    replayed = data(route_file) if route_file.is_file() else None
    ranking = {}
    if replayed and hits == set(replayed['withTitles']):
        base, batch = set(replayed['base']), set(replayed['batch'])
        ranking = dict(base=len(base), additional=len(hits-base), missing=len(base-hits),
                       baseHistory=[k for k,v in docs.items() if v in base],
                       baseShortlist=[k for k,v in docs.items() if v in batch],
                       onlyTitle=[k for k,v in docs.items() if v in hits-base])
    def reach(key):
        if key not in indexed: return '受限'
        if not rounds: return '未知'
        if key in cited_docs: return '引用'
        if key in selected: return '入选'
        if key in shown: return '候选'
        if key in hits: return '命中'
        return '未命中'
    retained = set(trace.get('retained',[]))
    writer = {int(i) for x in trace.get('deliveries',[]) if x.get('answered') and x['stage']=='分章撰写'
              for i,detail in x['entries'].items() if detail=='full'}
    def match(key, text):
        spans = {e:overlap(t,text) for e,(k,_,t) in ps.items() if key==k}
        ids = {e for e,size in spans.items() if size>=45}
        return dict(source=reach(key),span=max(spans.values(),default=0),windows=sorted(ids),
                    retained=sorted(retained & ids),written=sorted(writer & ids),cited=sorted(ids & cited))
    first = (journal.get('versions') or [{}])[0]
    priorCitations = {e for s in first.get('sections',[]) for i in s['items'] for e in i['evidence']}
    viaSource = {}
    for label,(key,quote) in witnesses.items():
        passages = {e for e,(k,_,_) in ps.items() if k==key}
        viaSource[label] = dict(fromSameDoc=sorted(passages),initialSourceCites=sorted(priorCitations & passages),
            finalSourceCites=sorted(cited & passages), relevantInitial=sorted(priorCitations & set(match(key,quote)['windows'])))
    return dict(sourceDetails=viaSource,ranking=ranking,hits=len(hits),shown=len(shown),selected=len(selected),windows=len(ps),read=len(retained),
                writer=len(writer),cites=len(cited),sources=len(cited_docs),rounds=len(rounds),
                status=v.get('status','未完成'),chapters=len(v.get('sections',[])),claims=len(items),
                chars=sum(len(i['text']) for i in items),pending=len(v.get('pending',[])),
                closed=sum(i['closed'] for i in journal.get('issues',[])),issues=len(journal.get('issues',[])),
                history={i:reach(key) for i,key in docs.items()},
                witnesses={k:match(*pair) for k,pair in witnesses.items()})


def charges(d):
    pairs = sorted(((p,data(p)) for p in d.glob('*.usage')),key=lambda pair:pair[1]['started'])
    receipts = [r for p,r in pairs]
    first = next((i+1 for i,r in enumerate(receipts) if r['phase']=='生成摘要'),None)
    split = {}
    if first:
        for phase,group in [('toDraft',pairs[:first]),('review',pairs[first:]),
                            ('atomic',[(p,r) for p,r in pairs if '逐分句' in data(p.with_suffix('.in'))[1]])]:
            split[phase] = dict(calls=len(group),seconds=round(sum(r['seconds'] for p,r in group),2),
                                estimate=round(sum(r['estimated'] for p,r in group),6))
    if any(abs(estimate(r['usage'])-r['estimated'])>1e-7 for r in receipts):
        raise ValueError('receipt mismatch')
    phases = {}
    for r in receipts:
        phases[r['phase']] = phases.get(r['phase'],0)+r['estimated']
    return dict(calls=len(receipts), phases=phases, split=split, active=round(sum(r['seconds'] for r in receipts),2), estimate=round(sum(phases.values()),6),
                elapsed=round(max((r['started']+r['seconds'] for r in receipts),default=0)-
                              min((r['started'] for r in receipts),default=0),1),
                **{k:sum(r['usage'][k] for r in receipts)
                   for k in ['input_tokens','cached_input_tokens','output_tokens']})


def chunks(items, ps):
    def render(group):
        lines = [f"{i['id']}【{i['kind']}】{i['text']} 仅可用 {i['evidence']}" for i in group]
        for e in sorted({e for i in group for e in i['evidence']}):
            lines.append(f"[{e}] {ps[e][1]}\n{ps[e][2]}")
        return '\n'.join(lines)
    group = []
    for item in items:
        if group and (len(group)>=9 or len(render(group+[item]))>21100):
            yield group, render(group)
            group = []
        group.append(item)
    if group:
        yield group, render(group)


def queue(root, history):
    os.umask(0o077)
    seed = lock(root)
    docs, witnesses = controls(history, root)
    indexed = set(data(root/'indexed.json'))
    plan = data(root/'design.json')
    checks = '\n'.join(f"{n}. {v}" for n,v in enumerate(plan['criteria'],1))
    cases, requests = {}, []
    for name in NAMES:
        d = root/name
        row = stats(d,indexed,docs,witnesses)
        row['cost'] = charges(d)
        cases[name] = row
        if row['status'] not in ('正式报告','阶段报告'):
            continue
        _,_,ps,_,v,items = read_trial(d)
        report = scrub(re.sub(r'(?m)^> .*$|(?<=# )阶段报告 · ','',v['markdown']))
        draft = data(d/'versions.json')['versions'][0]
        row['initialClaims'] = sum(len(s['items']) for s in draft['sections'])
        by_id = {i['id']:i for i in items}
        original = [i for s in draft['sections'] for i in s['items']]
        row['dropped'] = sum(i['id'] not in by_id for i in original)
        row['revised'] = sum(i['id'] in by_id and by_id[i['id']]['text'] != i['text'] for i in original)
        initial = scrub(re.sub(r'(?m)^> .*$|(?<=# )研究草稿 · ','',draft['markdown']))
        for phase,body in [('quality',report),('initial',initial)]:
            requests.append((name,phase,list(range(1,7)),['盲评',
                '主题为面向RSI的Infra。审阅这份匿名报告。对以下各点，只有明确给出可操作的区分、机制或判据，且没有自相矛盾，才能通过。仅提关键词不能通过。'
                'answers每项一次，id为数字。正确时basis必须直接逐字摘录报告一句中的连续原文，不加引号和省略号，未覆盖时留空。'
                'claims为空数组。strengths和weaknesses分别给最重要的一点，说明理由。\n'+checks,body]))
        source = '\n'.join(k+' 原段\n'+scrub(t) for k,(_,t) in witnesses.items())
        requests.append((name,'objection',['X','Y','Z'],['复核异议',
            '逐一对照给定的两处原段与匿名报告。只核对实质，不能凭相似主题或引文号判断。'
            'addressed 表示准确指出具体案例和对判断的限制，narrowed 表示明确收窄同一判断但没有用到该案例，'
            'excluded 表示明确给出不适用依据，omitted 表示未涉及，contradicted 表示说反或不当外推，unknown 表示不能判断。'
            '对 X、Y 各返回一次。另外对 Z 单独检查独立评测的访问限制与记录授权时间的建议是否区分，明确分列并标明性质算 addressed，仅有限制或建议之一算 narrowed，混成已发生的事实算 contradicted，均无算 omitted。basis 是报告内的一处逐字连续短引，不加引号或省略号。未提及留空。reason 说明差异。',
            source+'\n匿名报告\n'+report]))
        for group, content in chunks(items,ps):
            requests.append((name,'citations',[x['id'] for x in group],['盲评',
                '你是引文审计员。每一条只查该条标出的原段，逐分句理解后取最弱支持等级，每个编号只输出一次。'
                'supported 全部实质判断在引文支持范围内，partial 部分成立或遗漏边界，wrong 与原文实质冲突，unclear 无法确认。'
                '观点与假设允许合乎证据的明确条件推论，不要求方案已实现。严格检查归因、数字口径、范围与实测条件。'
                'claims 中逐项给 id、verdict 和短理由，指明具体依据或缺口。answers 为空，strengths 和 weaknesses 留空。',content]))
    random.Random(seed).shuffle(requests)
    index = {}
    judge = root/'judge'
    judge.mkdir(exist_ok=True)
    for n,(name,kind,ids,payload) in enumerate(requests,1):
        key = f'J{n}'
        path = judge/(key+'.in')
        if path.exists() and data(path)!=payload:
            raise ValueError('cannot change judge inputs')
        if not path.exists():
            save(path,payload)
        _,text,_,_ = prepare(path)
        index[key] = dict(name=name,kind=kind,ids=ids,hash=hashlib.sha256(text.encode()).hexdigest())
    if {p.stem for p in judge.glob('*.in')} != set(index):
        raise ValueError('stray judge request')
    save(root/'eval/map.json',index)
    save(root/'eval/cases.json',cases)
    print('locked', seed[:12], 'judge calls',len(requests))


if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('root',type=Path)
    parser.add_argument('history',type=Path)
    args = parser.parse_args()
    queue(args.root.resolve(),args.history.resolve())
