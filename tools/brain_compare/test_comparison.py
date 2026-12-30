"""Synthetic-only regression suite. Never starts Codex or opens a library."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import broker
from broker import estimate, save, data
from evaluate import digest, recover, overlap, lock
from privacy import scrub
from latency import plan


class ComparisonTests(unittest.TestCase):
    def test_replay_never_crosses_gap_or_drops_checks(self):
        a,b,c,d = [(str(i),3,800,"R"+str(i)) for i in range(4)]
        large = ("4",1,11700,"R5")
        seq = [a,b,c,d,a,None,b,c,large,a,a]
        groups = list(plan(seq))
        self.assertEqual(groups,[[a,b,c,d],[a],[b,c],[large],[a],[a]])
        self.assertEqual([x for g in groups for x in g],[x for x in seq if x])

    def test_grouped_quote_contract_is_opt_in(self):
        original = '逐分句 "part"'
        grouped = original + ' "basis" "evidence"'
        single = broker.transport("核验原文和推论",original)["items"]
        multiple = broker.transport("核验原文和推论",grouped)["items"]
        self.assertEqual(set(single["required"]),{"claim","part","verdict","reason"})
        self.assertEqual(set(multiple["required"]),set(single["required"]) | {"evidence","basis"})
        self.assertEqual(multiple["properties"]["evidence"]["type"], "integer")

    def test_scrub(self):
        for path in ('/Users/account/private', '~/研究/草稿', r'C:\Vault\notes', 'obsidian://open?x',
                     'https://example.com/id', 'me@example.com', '/tmp/instance', '播客/节目'):
            self.assertNotIn(path, scrub('参考：'+path))
        self.assertIn('周期缩短',scrub(r'条件 \alpha=0.5 时周期缩短'))
        self.assertIn('数字 52',scrub(r'{"quote":"\"数字 52\""}'))
        with self.assertRaises(ValueError):
            scrub('api_key=secret')

    def test_usage(self):
        self.assertEqual(estimate(dict(input_tokens=10000,cached_input_tokens=8000,output_tokens=1000)),0.37)
        with self.assertRaises(ValueError):
            estimate(dict(input_tokens=1,cached_input_tokens=2,output_tokens=1))

    def test_budget_and_oversize(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(broker,'ROOT',Path(folder)), \
             patch.object(broker.subprocess,'Popen') as start:
            d = Path(folder)/'A1'
            d.mkdir()
            f = d/'S1.in'
            save(f,['','题','甲'*31000])
            broker.complete(f,{})
            self.assertTrue(f.with_suffix('.failed').exists())
            self.assertFalse((d.parent/'halt').exists())
            g = d/'S2.in'
            save(g,['','问题','资料'])
            broker.complete(g,dict(previous=1470,reserve=40,cap=1500))
            self.assertEqual(data(d.parent/'halt')['why'],'budget')
            start.assert_not_called()

    def test_missing_receipt_stops_queue(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(broker,'ROOT',Path(folder)), \
             patch.object(broker.subprocess,'Popen') as start:
            d = Path(folder)/'A1'
            d.mkdir()
            start.return_value.communicate.return_value = ('','network')
            for n in (1,2):
                f = d/f'S{n}.in'
                save(f,['','问题','资料'])
                broker.complete(f,dict(previous=90,reserve=40,cap=1500))
            self.assertEqual(start.call_count,1)
            self.assertTrue((d/'S1.pending').exists())
            self.assertEqual(data(d.parent/'halt')['why'],'missing receipt')

    def test_one_authorized_reserve(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(broker,'ROOT',Path(folder)):
            d = Path(folder)/'A1'
            d.mkdir()
            config = {'maxUnconfirmed':6,'unknownRequests':['prior']*5}
            token = d/'R10.pending'
            exc = broker.subprocess.TimeoutExpired('test',600)
            save(token,dict(name='A1/R10'))
            self.assertTrue(broker.quarantine(token,config,exc))
            self.assertEqual(len(broker.buffers()),1)
            save(token,dict(name='A1/R10'))
            self.assertFalse(broker.quarantine(token,config,exc))
            self.assertTrue(token.exists())

    def test_slice_identity(self):
        record = dict(offset=1,length=2,digest=digest('时间'))
        self.assertEqual(recover(record,'总时间'), '时间')
        with self.assertRaises(ValueError):
            recover(record,'总开销')
        self.assertEqual(overlap(' ＡＩ：时间  2 小时','ai时间2小时'),7)

    def test_lock(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for key in ('design','counts','indexed','allowed'):
                save(root/(key+'.json'),{})
            for name in broker.NAMES:
                d = root/name
                d.mkdir()
                save(d/'done.json',True)
            first = lock(root)
            self.assertEqual(lock(root),first)
            save(root/'A1/new.usage',{})
            with self.assertRaises(ValueError):
                lock(root)


if __name__=='__main__': unittest.main()
