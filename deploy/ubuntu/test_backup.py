"""Run with Python 3.11+, age and age-keygen on PATH. No live server required."""
import contextlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import backup


@unittest.skipUnless(shutil.which('age') and shutil.which('age-keygen'), 'Install age for recovery tests')
class Backups(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.books = self.base/'books'
        self.private = self.base/'private'
        self.uploads = self.private/'uploads'
        self.root = self.base/'backups'
        self.uploads.mkdir(parents=True)
        self.books.mkdir()
        self.identity = self.base/'test.key'
        self.pub = self.base/'test.pub'
        subprocess.run(['age-keygen', '-o', str(self.identity)], stderr=subprocess.DEVNULL, check=True)
        self.pub.write_bytes(subprocess.check_output(['age-keygen','-y',str(self.identity)]))
        (self.books/'One.abook').write_bytes(b'book one')
        (self.uploads/'Two.abook').write_bytes(b'book two')
        (self.uploads/'.dobooks-partial').write_bytes(b'unfinished')
        (self.private/'invite.json').write_bytes(b'private')
        (self.private/'identity.json').write_text('{"serverId":"test","clients":{}}')
        self.position = 'position-' + 'a'*64 + '.json'
        (self.private/self.position).write_text('{"positionMs":120}')

    def save(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return backup.save(self.books, self.private, self.root, self.pub, keep=2)

    def test_roundtrip_and_exclusions(self):
        history = {'schema': 1, 'goal': 30, 'books': {}}
        key = 'plan-' + 'd'*64 + '.json'
        plan = {'version': 1, 'value': {'rank': 10, 'status': 'want'}}
        (self.private/key).write_text(json.dumps(plan))
        (self.private/'listening-v1.json').write_text(json.dumps(history))
        styles = {'revision': 2, 'styles': {'active': {}, 'saved': {}}}
        (self.private/'appearance-v1.json').write_text(json.dumps(styles))
        first = self.save()
        dest = self.base/'restore'
        backup.restore(first, dest, self.identity)
        self.assertEqual(json.loads((dest/'private/listening-v1.json').read_bytes()), history)
        self.assertEqual(json.loads((dest/'private/appearance-v1.json').read_bytes()), styles)
        self.assertEqual(json.loads((dest/'private'/key).read_bytes()), plan)
        self.assertEqual((dest/'books/One.abook').read_bytes(), b'book one')
        self.assertEqual((dest/'private/uploads/Two.abook').read_bytes(), b'book two')
        self.assertEqual(json.loads((dest/'private'/self.position).read_bytes())['positionMs'], 120)
        self.assertFalse((dest/'private/uploads/.dobooks-partial').exists())
        self.assertFalse((dest/'private/invite.json').exists())
        with self.assertRaises(ValueError):
            backup.restore(first, dest, self.identity)

    def test_corruption_is_detected_and_not_carried_forward(self):
        first = self.save()
        target = backup.hash_file(self.books/'One.abook')+'.age'
        (first/target).write_bytes(b'damage')
        dest = self.base/'restore'
        with self.assertRaises(ValueError):
            backup.restore(first, dest, self.identity)
        self.assertFalse(dest.exists())
        second = self.save()
        self.assertNotEqual((second/target).read_bytes(), b'damage')
        backup.restore(second, dest, self.identity)

    def test_reuse_and_retention_only_after_success(self):
        first = self.save()
        second = self.save()
        obj = backup.hash_file(self.books/'One.abook')+'.age'
        self.assertTrue((first/obj).samefile(second/obj))
        with patch.object(backup, 'encrypt', side_effect=OSError('disk full')):
            with self.assertRaises(OSError):
                self.save()
        self.assertEqual(set(self.root.iterdir()), {first,second})
        (self.private/self.position).write_text('{"positionMs":300}')
        newest = self.save()
        self.assertIn(newest, backup.snapshots(self.root))
        self.assertEqual(len(backup.snapshots(self.root)), 2)
        self.assertTrue((newest/obj).exists())
        dest = self.base/'recovered'
        backup.restore(newest, dest, self.identity)
        self.assertEqual(json.loads((dest/'private'/self.position).read_bytes())['positionMs'], 300)

    def test_missing_identity_preserves_last_good_snapshot(self):
        good = self.save()
        (self.private/'identity.json').unlink()
        with self.assertRaises(ValueError):
            self.save()
        self.assertEqual(backup.snapshots(self.root), [good])


if __name__ == '__main__':
    unittest.main()
