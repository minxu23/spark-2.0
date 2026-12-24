import fcntl
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

from packages.foundation.workspace import Workspace


class LegacyMigration(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.source = self.root / "old #1.sqlite"
        self.db = self.root / "service.sqlite"
        self.lock = self.root / "service.lock"
        self.lock.touch()
        Workspace(self.db, "cloud", "x" * 43)
        self.dst = sqlite3.connect(self.db)
        self.addCleanup(self.dst.close)
        self.dst.executescript("""
            INSERT INTO members VALUES('m','member','synthetic',0,1);
        """)
        self.src = sqlite3.connect(self.source)
        self.addCleanup(self.src.close)
        self.src.executescript("""
            CREATE TABLE accounts(id PRIMARY KEY,role,status,nickname,password_hash,
                disabled_at,closing_at,closing_by,purging_at,closed_at);
            INSERT INTO accounts VALUES('a','editor','active','小云','SECRET',NULL,NULL,NULL,NULL,NULL),
                ('b','user','active','别人','SECRET',NULL,NULL,NULL,NULL,NULL);
            CREATE TABLE public_notes(id,account_id,path,kind,visibility,quote,text,published_at,created_at);
            INSERT INTO public_notes VALUES
                ('1','a','a.md','note','public','原话','评论',10,9),
                ('2','a','b.md','reflection','public','','读后感',NULL,8),
                ('3','a','p','note','private','','SECRET',1,1),
                ('4','b','p','note','public','','SECRET',1,1),
                ('5','a','h','note','public','','SECRET',1,1),
                ('6','a','p','highlight','private','SECRET','',1,1);
            CREATE TABLE square_items(path,status,title);
            INSERT INTO square_items VALUES('a.md','active','文章'),('h','hidden','SECRET');
            CREATE TABLE recommend_blocks(path);
            INSERT INTO recommend_blocks VALUES('blocked');
            CREATE TABLE recommendations(id,account_id,path,note,first_at,withdrawn_at,hidden_at);
            INSERT INTO recommendations VALUES
                ('1','a','dir/剪藏.md','推荐',11,12,NULL),
                ('2','a','blocked','SECRET',11,NULL,NULL),
                ('3','a','down','SECRET',11,NULL,12),
                ('4','a','ok.md','',13,NULL,NULL);
        """)

    def cli(self, *flags, account='a', member='m', source=None, ok=True):
        result = subprocess.run([sys.executable, '-m', 'packages.foundation.legacy_publications',
            '--source', source or self.source, '--state', self.root, '--account', account,
            '--member', member, *flags], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if ok else 1, result.stderr)
        self.assertNotIn('SECRET', result.stdout + result.stderr)
        return result.stdout

    def test_history(self):
        before = self.source.read_bytes(), self.db.read_bytes()
        self.assertIn('新增 4', self.cli())
        self.assertEqual(before, (self.source.read_bytes(), self.db.read_bytes()))
        self.assertIn('新增 4', self.cli('--apply'))
        self.assertIn('新增 0', self.cli('--apply'))
        self.assertEqual(before[0], self.source.read_bytes())
        self.assertEqual(self.dst.execute("""SELECT source_kind,title,text,created,withdrawn
            FROM legacy_publications WHERE author='m' AND nickname='小云' ORDER BY created""").fetchall(),
            [('reflection','b','读后感',8,0), ('note','文章','原话\n\n评论',10,0),
             ('recommendation','剪藏','推荐',11,12), ('recommendation','ok','',13,0)])
        self.assertFalse(self.dst.execute("SELECT 1 FROM publications").fetchone())
        self.assertEqual(self.dst.execute("""SELECT count(*) FROM audit WHERE actor='admin-cli'
            AND action='legacy_publications_import' AND target='m'""").fetchone(), (2,))
        self.cli('--apply', member='owner', ok=False)
        self.cli(account='b', ok=False)
        self.src.execute("UPDATE public_notes SET account_id='b' WHERE id='1'")
        self.src.commit()
        self.cli('--apply', account='b', member='owner', ok=False)
        self.assertEqual(self.dst.execute('SELECT * FROM legacy_publication_bindings').fetchall(),
                         [('a','m')])

    def test_publication_order(self):
        self.src.executescript("""
            UPDATE public_notes SET published_at=11 WHERE id='2';
            INSERT INTO public_notes VALUES
                ('z','a','z.md','note','public','原话','评论',11,1),
                ('a','a','a.md','note','public','原话','评论',11,2);
        """)
        self.cli('--apply')
        self.cli('--apply')
        self.assertEqual(self.dst.execute("""SELECT created,source_kind,source_id
            FROM legacy_publications ORDER BY ordinal""").fetchall(), [
                (13,'recommendation','4'), (11,'note','a'), (11,'note','z'),
                (11,'recommendation','1'), (11,'reflection','2'), (10,'note','1')])

    def test_removed_draft_is_not_a_moderation_block(self):
        self.src.execute("INSERT INTO square_items VALUES('dir/剪藏.md','removed','草稿')")
        self.src.commit()
        self.cli('--apply')
        self.assertEqual(self.dst.execute("SELECT title,withdrawn FROM legacy_publications WHERE withdrawn>0").fetchall(), [('剪藏',12)])

    def test_upgrade_and_paging(self):
        self.dst.execute("DROP TABLE legacy_publications")
        self.dst.commit()
        self.src.executemany("INSERT INTO public_notes VALUES(?, 'a','old.md','note','public','','正文',10,9)",
                             [(str(i),) for i in range(100,160)])
        self.src.commit()
        self.assertIn('新增 64', self.cli(member='owner'))
        self.cli('--apply', member='owner')
        space = Workspace(self.db, 'cloud')
        def call(op, **kw):
            return space.call("publication_"+op, "x"*43, kw)
        posted = call('publish', request='new',kind='clip',title='新推荐',text='正文',nickname='昵称',confirm=True)
        page = call('history')
        self.assertEqual(page['items'][0], posted)
        records = page['items']
        while page['next'] is not None:
            page = call('history', before=page['next'])
            records.extend(page['items'])
        self.assertEqual(len({item['id'] for item in records}),65)
        self.assertEqual([item['seq'] for item in records[1:]],list(range(-1,-65,-1)))
        self.assertEqual(call('list')['items'], [dict(posted, author='owner')])
        self.assertNotIn('source_id', str(records))
        self.assertNotIn('SECRET', str(records))
        self.assertEqual(records[1]['legacyKind'],'recommendation')
        from packages.foundation.workspace import Problem
        with self.assertRaises(Problem):
            call('withdraw', id=records[1]['id'], confirm=True)

    def test_later_restrictions_survive_stale_snapshot(self):
        self.cli('--apply', member='owner')
        self.src.executescript("""
            UPDATE recommendations SET hidden_at=25,withdrawn_at=24 WHERE id='4';
            UPDATE public_notes SET visibility='private' WHERE id='1';
        """)
        self.cli('--apply', member='owner')
        self.src.executescript("""
            UPDATE recommendations SET hidden_at=NULL,withdrawn_at=NULL WHERE id='4';
            UPDATE public_notes SET visibility='public' WHERE id='1';
        """)
        self.cli('--apply', member='owner')
        self.assertEqual(self.dst.execute("SELECT text,withdrawn FROM legacy_publications WHERE suppressed=1 ORDER BY withdrawn").fetchall(),[('',0),('',24)])
        space=Workspace(self.db,'cloud')
        self.assertEqual(len(space.call('publication_history','x'*43,{})['items']),2)

    def test_rollback(self):
        self.dst.executescript("""CREATE TRIGGER fail BEFORE INSERT ON audit BEGIN
            SELECT RAISE(ABORT,'SECRET'); END;""")
        self.cli('--apply', ok=False)
        self.assertFalse(self.dst.execute("SELECT 1 FROM legacy_publications").fetchone())
        self.assertFalse(self.dst.execute("""SELECT 1 FROM sqlite_master
            WHERE name='legacy_publication_bindings'""").fetchone())

    def test_access(self):
        for change in ("role='admin'", "status='disabled'", "closing_at=1", "purging_at=1",
                       "closed_at=1", "nickname=NULL"):
            self.src.execute("""UPDATE accounts SET role='editor',status='active',closing_at=NULL,
                purging_at=NULL,closed_at=NULL,nickname='小云' WHERE id='a'""")
            self.src.execute("UPDATE accounts SET " + change + " WHERE id='a'")
            self.src.commit()
            self.cli('--apply', ok=False)
        self.cli(account='b', member='missing', ok=False)
        for change in ("expires=1", "role='guest',expires=0", "role='member',active=0"):
            self.dst.execute("UPDATE members SET " + change + " WHERE id='m'")
            self.dst.commit()
            self.cli(account='b', ok=False)
        self.dst.execute("INSERT INTO account_deletions(member,due) VALUES('owner',1)")
        self.dst.commit()
        self.cli(account='b', member='owner', ok=False)

    def test_files(self):
        with self.lock.open() as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            self.cli('--apply', ok=False)
        link = self.root / 'link'
        link.symlink_to(self.source)
        self.cli(source=link, ok=False)
        sidecar = Path(str(self.source) + '-wal')
        sidecar.touch()
        self.cli(ok=False)
        sidecar.rename(self.root / 'empty')
        self.src.execute("PRAGMA journal_mode=WAL").fetchone()
        self.src.close()
        self.cli(ok=False)
