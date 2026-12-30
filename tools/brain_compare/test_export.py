"""Offline integration of locking, separate anonymous reviewers, and the reader."""
from pathlib import Path
import hashlib
import tempfile
import unittest
from unittest.mock import patch

from broker import data, estimate, NAMES, prepare, save
from evaluate import digest, queue
from publish import export


class TestBlindReview(unittest.TestCase):
    def test_complete_reviews_cannot_grade_a_draft(self):
        with tempfile.TemporaryDirectory() as path:
            root = Path(path)
            save(root/'design.json',dict(criteria=['检查']*6,previous=81.47163,cap=1500))
            save(root/'counts.json',dict(scanned=1,indexed=1,windows=1))
            save(root/'indexed.json',['d'])
            save(root/'allowed.json',['d'])
            quote = '观察到返工发生。'*10
            for name in NAMES:
                d = root/name
                d.mkdir()
                if name=='B3':
                    save(d/'failure.json','unavailable')
                else:
                    save(d/'done.json',True)
                save(d/'rows.json',[dict(id='d',windows=[dict(text=quote)],title='公开资料')])
                save(d/'rounds.json',[dict(routes=[['d']],candidates=['d'])])
                save(d/'trace.json',dict(windows=[dict(offset=0,length=len(quote),digest=digest(quote),id=1,
                                                       paragraph=1,source=1)],retained=[1]))
                item = dict(id='C1.1',kind='事实',text='观察到返工发生。',evidence=[1])
                draft = dict(status='研究草稿',markdown='# 研究草稿 · 试验\n\n观察到返工发生。 [E1]',
                             sections=[dict(items=[item])])
                final = dict(draft,status='正式报告',markdown='# 试验\n\n观察到返工发生。 [E1]') if name!='A2' else draft
                save(d/'versions.json',dict(versions=[draft,final]))
                save(d/'status.json',final['status'])
                (d/'report.md').write_text(final['markdown']+'\n\n## 引用索引\n')
            with patch('evaluate.controls',return_value=({'R11':'d'},{'X':('d',quote),'Y':('d',quote)})):
                queue(root,root)
            index = data(root/'eval/map.json')
            self.assertEqual(len(index),16)
            for k,meta in index.items():
                f = root/'judge'/(k+'.in')
                phase, text, _, _ = prepare(f)
                self.assertNotIn('研究草稿',text)
                u = dict(input_tokens=50,cached_input_tokens=10,output_tokens=10)
                save(f.with_suffix('.usage'),dict(phase=phase,estimated=estimate(u),usage=u,started=0,seconds=1,
                                                 model='test',inputHash=hashlib.sha256(text.encode()).hexdigest()))
                save(f.with_suffix('.out'),dict(answers=[dict(id=i,correct=True,basis='观察到返工发生' if i!=6 else '虚构一个原句')
                                                        for i in range(1,7)],claims=[dict(id='C1.1',verdict='supported',reason='一致')],
                                              results=[dict(id=i,decision='omitted',basis='',reason='未提及') for i in 'XYZ']))
            export(root,root/'output')
            results = data(root/'output/comparison.json')['trials']
            self.assertNotIn('score',results['A2'])
            self.assertNotIn('score',results['B3'])
            self.assertEqual(results['B3']['status'],'未完成')
            self.assertEqual(results['A3']['score'],5)
            self.assertIn('quality.6',results['A3']['unchecked'])
            self.assertEqual(results['B2']['witnesses']['X']['cited'],[1])
            self.assertEqual(results['B2']['support']['supported'],1)
