"""Offline tests. Run with age and age-keygen on PATH."""
import contextlib
import copy
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import backup
import drive_backup as db


class MemoryDrive:
    def __init__(self):
        self.data = {}
        self.items = {}
        self.add(dict(name='Backups', mimeType=db.FOLDER, appProperties=dict(job='family')))
        self.reads = []

    def add(self, meta):
        uid = 'object-' + str(10000+len(self.items))
        item = dict(meta, id=uid, shared=False, trashed=False, ownedByMe=True)
        self.items[uid] = item
        return copy.deepcopy(item)

    def listing(self, parent):
        return [copy.deepcopy(i) for i in self.items.values() if i.get('parents') == [parent]]

    def api(self, method='GET', suffix='', body=None):
        if method == 'POST':
            return self.add(body)
        item = self.items[suffix[1:]]
        if method == 'PATCH':
            assert list(body) == ['appProperties']
            item.update(body)
        return copy.deepcopy(item)

    def upload(self, meta, src, size):
        data = src.read()
        assert len(data) == size and data.startswith(db.AGE)
        item = self.add(dict(meta, size=str(size), sha256Checksum=hashlib.sha256(data).hexdigest()))
        self.data[item['id']] = data
        return item

    def download(self, item, dest=None):
        data = self.data[item['id']]
        self.reads.append(item['name'])
        db.check(hashlib.sha256(data).hexdigest() == item['sha256Checksum'], 'Checksum mismatch')
        if dest is not None:
            dest.write(data)


@unittest.skipUnless(shutil.which('age') and shutil.which('age-keygen'), 'Install age for restore tests')
class RoundTrip(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.drive = MemoryDrive()
        self.identity = self.root/'key'
        self.pub = self.root/'pub'
        subprocess.run(['age-keygen', '-o', self.identity], check=True, stderr=subprocess.DEVNULL)
        self.pub.write_bytes(subprocess.check_output(['age-keygen', '-y', self.identity]))
        self.books, self.private = self.root/'books', self.root/'private'
        self.books.mkdir()
        (self.private/'uploads').mkdir(parents=True)
        (self.books/'Original.abook').write_bytes(b'original book')
        (self.private/'uploads/Upload.abook').write_bytes(b'uploaded book')
        (self.private/'identity.json').write_text('{"serverId":"example","clients":{}}')
        self.position = self.private/('position-'+'a'*64+'.json')
        self.position.write_text('{"positionMs":42}')
        self.details = self.private/('details-'+'a'*64+'.json')
        self.details.write_text(json.dumps({'version': 1, 'value': {'collections': ['Fiction'], 'series': 'Volumes'}}))
        self.passages = self.private/('passages-'+'a'*64+'.json')
        self.passages.write_text(json.dumps({'items': {'b'*43: {'track': 0, 'ms': 42, 'note': 'sample note'}}}))
        self.output = self.root/'recovery'
        self.save()

    def save(self):
        self.snap = backup.save(self.books, self.private, self.root/'vault', self.pub)

    def archive(self):
        return db.Archive(self.drive, 'object-10000', 'family', b'x'*32, create=True)

    def send(self):
        with contextlib.ExitStack() as stack:
            db.send(self.archive(), db.sources(self.root/'vault', stack))

    def test_round_trip_deduplication_and_historical_restore(self):
        first = self.snap.name
        self.send()
        self.send()
        self.assertEqual(len(self.drive.data), 3)
        self.assertEqual(len(self.drive.reads), 3)
        self.assertTrue(self.drive.reads[-1].startswith('dobooks-'))
        self.assertNotIn('Original', str(self.drive.items))
        self.assertNotIn(backup.hash_file(self.books/'Original.abook'), str(self.drive.items))
        self.position.write_text('{"positionMs":99}')
        self.save()
        self.send()
        self.assertEqual(len(self.drive.data), 4)
        self.assertEqual(db.recover(self.archive(), self.identity, 'age'), self.snap.name)
        self.assertEqual(len(self.drive.reads), 5)
        for name, expected in [(first, 42), (self.snap.name, 99)]:
            dest = self.output/name
            db.recover(self.archive(), self.identity, 'age', dest, name)
            self.assertEqual((dest/'books/Original.abook').read_bytes(), b'original book')
            self.assertEqual((dest/'private/uploads/Upload.abook').read_bytes(), b'uploaded book')
            self.assertEqual(json.loads((dest/'private'/self.position.name).read_bytes())['positionMs'], expected)
            self.assertEqual((dest/'private'/self.passages.name).read_bytes(), self.passages.read_bytes())
            self.assertEqual((dest/'private'/self.details.name).read_bytes(), self.details.read_bytes())
            with self.assertRaises(db.DriveError):
                db.recover(self.archive(), self.identity, 'age', dest)

    def test_interrupted_upload_reuses_bytes_only_after_readback(self):
        with patch.object(self.drive, 'download', side_effect=OSError('offline')):
            with self.assertRaises(OSError):
                self.send()
        self.assertEqual(len(self.drive.data), 1)
        with self.assertRaises(db.DriveError):
            self.archive().latest()
        self.send()
        self.assertEqual(len(self.drive.data), 3)
        self.assertEqual(len(self.drive.reads), 3)
        self.assertEqual(self.archive().latest(), self.snap.name)

    def test_corruption_prevents_publication(self):
        self.send()
        uid = next(iter(self.drive.data))
        self.drive.data[uid] += b'damage'
        with self.assertRaises(db.DriveError):
            db.recover(self.archive(), self.identity, 'age', self.output)
        self.assertFalse(self.output.exists())
        self.assertFalse(list(self.root.glob('.drive-*')))

    def test_tamper_and_missing_object_detected(self):
        self.send()
        uid = next(iter(self.drive.data))
        self.drive.items[uid]['appProperties']['verified'] = 'f'*64
        with self.assertRaises(db.DriveError):
            self.send()
        del self.drive.items[uid]
        with self.assertRaises(db.DriveError):
            db.recover(self.archive(), self.identity, 'age')

    def test_unexpected_folder_and_inventory(self):
        self.drive.items['object-10000']['shared'] = True
        with self.assertRaises(db.DriveError):
            self.send()
        self.drive.items['object-10000']['shared'] = False
        (self.snap/'unexpected.age').write_bytes(b'oops')
        with self.assertRaises(db.DriveError):
            self.send()
        self.assertFalse(self.drive.data)

    def test_refuse_plaintext_even_with_matching_receipt(self):
        path = self.snap/'metadata.age'
        path.write_bytes(b'plaintext')
        receipt = self.snap/'receipt.json'
        data = json.loads(receipt.read_bytes())
        data['metadata'] = backup.hash_file(path)
        receipt.write_text(json.dumps(data))
        with self.assertRaises(db.DriveError):
            self.send()
        with self.assertRaises(db.DriveError):
            self.archive().latest()


class Guardrails(unittest.TestCase):
    def test_no_old_or_future_backups(self):
        for year in ['2000', '2999']:
            with self.assertRaises(db.DriveError):
                db.freshness('dobooks-'+year+'0101T000000000000Z-1234abcd', 24)

    def test_download_fails_on_early_end_or_mismatch(self):
        client = db.Drive({})
        with patch.object(client, 'auth', return_value={}), \
             patch('http.client.HTTPSConnection') as connection:
            response = connection.return_value.getresponse.return_value
            response.status = 200
            for payload in [b'abc', b'abcde', b'wxyz']:
                response.read.side_effect = [payload, b'']
                with self.assertRaises(db.DriveError):
                    client.download(dict(size='4', id='example-item', sha256Checksum=hashlib.sha256(b'abcd').hexdigest()),
                                    io.BytesIO())


if __name__ == '__main__':
    unittest.main()
