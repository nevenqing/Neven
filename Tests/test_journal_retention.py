import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import journal_retention as jr


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value))


class Retention(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.now = dt.datetime.now(jr.ZONE)
        self.ctl = self.home / '.vchat/data'
        self.root = self.home / '.local/share/vchat-snapshots'
        self.daily = self.home / '.local/share/vchat-diary'
        self.pointer = self.ctl / 'vchat-snapshot.json'
        self.queue = (self.now.date(), set())
        save(self.home / '.config/wechat-diary/config.json', dict(expected_source_id='account',
             data_dir=str(self.ctl), snapshot_root=str(self.root), output_root=str(self.daily)))
        save(self.ctl / 'vchat-snapshot-managed.json', jr.MARKER)
        (self.ctl / 'vchat-refresh.lock').touch()
        self.old = self.make_snapshot('a', 32)
        self.active = self.make_snapshot('b', 1)
        save(self.pointer, self.active)
        self.current = self.make_run(self.active, 1)
        self.expired = self.make_run(self.old, 32)
        self.old_folder = self.root / self.old['snapshot_id']
        self.legacy = self.ctl / 'decrypted/message/message_0.db'
        save(self.legacy, 1)
        os.utime(self.legacy, (1, 1))

    def make_snapshot(self, letter, days):
        key = letter * 32
        folder = self.root / key
        save(folder / 'decrypted/message/message_0.db', 123)
        outputs = jr.files(folder / 'decrypted')
        receipt = dict(version=1, snapshot_id=key, output_relative=key + '/decrypted',
                       snapshot_root=str(self.root), outputs=outputs, state='partial',
                       created_at=(self.now - dt.timedelta(days=days-1)).isoformat(),
                       source_identity=dict(id='account', verified=True, snapshot_id=key),
                       source_files={**outputs, 'message/message_resource.db': None})
        save(folder / 'receipt.json', receipt)
        return receipt

    def make_run(self, receipt, age):
        day = (self.now.date() - dt.timedelta(days=age)).isoformat()
        run = self.daily / day / 'run-20200101T010101Z-01234567'
        for name in jr.FILES:
            save(run / name, [])
        save(run / 'manifest.json', dict(schema_version=1, date=day, timezone='Asia/Shanghai',
             snapshot_created_at=receipt['created_at'], collected_at=receipt['created_at'],
             source_identity=receipt['source_identity'], snapshot_generation=receipt['snapshot_id'],
             pages=1, export_complete=True, reused_snapshot=False,
             coverage={'all_snapshot_message_shards_counted': True}))
        for f in run.iterdir():
            os.utime(f, (1, 1))
        self.page = self.home / 'Library/Application Support/SuishouInbox/JournalPages' / (day + '.json')
        save(self.page, dict(items=[], generation=dict(waitingForWeChat=False, waitingForFeishu=False)))
        return run

    def plan(self, legacy=False):
        return set(jr.plan(self.home, self.now, self.queue, legacy))

    def test_retention(self):
        self.assertEqual(self.plan(), {self.old_folder, self.expired})
        self.assertEqual(self.plan(True), self.plan() | {self.ctl / 'decrypted'})
        self.make_run(self.make_snapshot('c', 30), 30)
        self.assertFalse(any(p.parent.parent == self.daily and p != self.expired for p in self.plan()))
        self.assertTrue(self.current.exists())

    def test_pending_and_incomplete(self):
        self.queue[1].add(dt.date.fromisoformat(self.page.stem))
        self.assertNotIn(self.expired, self.plan())
        self.queue[1].clear()
        page = jr.read(self.page)
        page['generation']['waitingForLocal'] = True
        save(self.page, page)
        self.assertNotIn(self.expired, self.plan())
        page['generation'].pop('waitingForLocal')
        page['generation']['waitingForFeishuCalendar'] = True
        save(self.page, page)
        self.assertNotIn(self.expired, self.plan())
        self.page.unlink()
        self.assertNotIn(self.expired, self.plan())

    def test_wechat_retry(self):
        yesterday = self.page.with_name(self.current.parent.name + '.json')
        save(yesterday, dict(generation=dict(waitingForWeChat=True)))
        with self.assertRaises(ValueError):
            self.plan()

    def test_bad_publication(self):
        save(self.pointer, {**self.active, 'state': 'failed'})
        with self.assertRaises(ValueError):
            self.plan()
        save(self.pointer, self.active)
        (self.current / 'messages.json').unlink()
        with self.assertRaises(ValueError):
            self.plan()

    def test_unknown_and_symlink(self):
        (self.expired / 'diary.md').touch()
        (self.old_folder / 'extra').symlink_to(self.pointer)
        self.assertFalse(self.plan())

    @patch.object(jr, 'idle')
    @patch.object(jr, 'schedule')
    def test_run(self, schedule, idle):
        schedule.return_value = self.queue
        idle.return_value = False
        jr.clean(self.home, True)
        self.assertTrue(self.expired.exists())
        idle.return_value = True
        with (self.ctl / 'vchat-refresh.lock').open('rb') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                jr.clean(self.home, True)
        self.assertTrue(self.old_folder.exists())
        jr.clean(self.home, True)
        self.assertTrue(self.current.exists() and self.legacy.exists() and self.page.exists())
        self.assertFalse(self.expired.exists() or self.old_folder.exists())
        self.assertFalse(self.plan())
        jr.clean(self.home, True, True)
        self.assertFalse(self.legacy.exists())
        self.assertTrue((self.ctl / 'decrypted').exists())


if __name__ == '__main__':
    unittest.main()
