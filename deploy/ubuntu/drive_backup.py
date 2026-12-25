#!/usr/bin/env python3
"""Upload DoBooks ciphertext or recover a verified copy from Google Drive."""
import argparse
import configparser
import contextlib
import datetime as dt
import hashlib
import hmac
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlencode, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup


HOST = 'www.googleapis.com'
FOLDER = 'application/vnd.google-apps.folder'
BINARY = 'application/octet-stream'
FIELDS = 'id,name,mimeType,parents,ownedByMe,shared,trashed,appProperties,size,sha256Checksum'
CHUNK = 8 * 1024**2
AGE = b'age-encryption.org/v1\n'


class DriveError(Exception):
    """Safe to display, without any provider data or local file paths."""


def check(value, message):
    if not value:
        raise DriveError(message)


def identifier(value):
    check(re.fullmatch(r'[\w-]{10,200}', value, re.ASCII), 'Invalid Drive ID')
    return value


def credentials(directory):
    """Use an existing private backup parent, drive.file grant and receipt secret."""
    cfg = configparser.ConfigParser(interpolation=None)
    with (directory/'rclone.conf').open(encoding='utf-8-sig') as src:
        cfg.read_file(src)
    check(len(cfg.sections()) == 1, 'Expected a single Drive remote')
    remote = cfg[cfg.sections()[0]]
    check(remote['type'] == 'drive' and remote['scope'] == 'drive.file'
          and not remote.get('team_drive'), 'Expected a personal drive.file remote')
    grant = dict(grant_type='refresh_token', client_id=remote['client_id'],
                 client_secret=remote['client_secret'],
                 refresh_token=json.loads(remote['token'])['refresh_token'])
    job = json.loads((directory/'job.json').read_bytes())
    parent = identifier(job['base'])
    key = (directory/'mac.key').read_bytes()
    check(len(key) == 32, 'Invalid receipt key')
    scoped = hmac.digest(key, ('dobooks-drive-v1/' + parent).encode(), 'sha256')
    return grant, parent, job['job'], scoped


class Drive:
    """Bounded-memory Drive v3 client. No delete or overwrite operations."""
    def __init__(self, grant):
        self.grant = grant
        self.expires = 0

    def auth(self):
        if time.monotonic() >= self.expires:
            with contextlib.closing(http.client.HTTPSConnection('oauth2.googleapis.com', timeout=60)) as conn:
                conn.request('POST', '/token', urlencode(self.grant),
                             {'Content-Type': 'application/x-www-form-urlencoded'})
                res = conn.getresponse()
                check(res.status == 200, f'OAuth HTTP {res.status}')
                data = json.loads(res.read(65536))
            check(data['scope'].split() == ['https://www.googleapis.com/auth/drive.file'],
                  'Unexpected Google access scope')
            self.token = data['access_token']
            self.expires = time.monotonic() + int(data['expires_in']) - 120
        return {'Authorization': 'Bearer ' + self.token}

    def api(self, method='GET', suffix='', body=None, **params):
        headers = self.auth()
        if body is not None:
            headers['Content-Type'] = 'application/json'
            body = json.dumps(body).encode()
        params.setdefault('fields', FIELDS)
        with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=100)) as conn:
            conn.request(method, '/drive/v3/files' + suffix + '?' + urlencode(params), body, headers)
            res = conn.getresponse()
            check(res.status == 200, f'Drive API HTTP {res.status}')
            return json.loads(res.read(8 << 20))

    def listing(self, parent):
        page = {}
        while True:
            result = self.api(q=f"'{identifier(parent)}' in parents and trashed=false",
                              fields=f'nextPageToken,incompleteSearch,files({FIELDS})',
                              pageSize=1000, **page)
            check(not result.get('incompleteSearch'), 'Drive listing incomplete')
            yield from result['files']
            if not result.get('nextPageToken'):
                break
            page['pageToken'] = result['nextPageToken']

    def upload(self, meta, src, size):
        headers = dict(self.auth(), **{'Content-Type': 'application/json',
                                       'X-Upload-Content-Type': BINARY,
                                       'X-Upload-Content-Length': str(size)})
        url = '/upload/drive/v3/files?' + urlencode(dict(uploadType='resumable', fields=FIELDS))
        with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=120)) as conn:
            conn.request('POST', url, json.dumps(meta).encode(), headers)
            res = conn.getresponse()
            check(res.status == 200, f'Drive upload start HTTP {res.status}')
            target = urlsplit(res.getheader('Location'))
            check(target.scheme == 'https' and target.netloc == HOST
                  and target.path.startswith('/upload/'), 'Unexpected upload endpoint')
            res.read(65536)
            start = 0
            while start < size:
                chunk = src.read(min(CHUNK, size-start))
                check(chunk, 'Unexpected end of ciphertext')
                end = start + len(chunk)
                headers = self.auth()
                headers.update({'Content-Type': BINARY, 'Content-Range': f'bytes {start}-{end-1}/{size}'})
                conn.request('PUT', target.path + '?' + target.query, chunk, headers)
                res = conn.getresponse()
                if end == size:
                    check(res.status in (200, 201), f'Drive upload HTTP {res.status}')
                    return json.loads(res.read(65536))
                check(res.status == 308 and res.getheader('Range') == f'bytes=0-{end-1}',
                      f'Incomplete chunk HTTP {res.status}')
                res.read(65536)
                start = end

    def download(self, item, dest=None):
        size = int(item['size'])
        digest = hashlib.sha256()
        with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=180)) as conn:
            conn.request('GET', '/drive/v3/files/' + identifier(item['id']) + '?alt=media',
                         headers=self.auth())
            res = conn.getresponse()
            check(res.status == 200, f'Drive download HTTP {res.status}')
            received = 0
            while chunk := res.read(1024**2):
                received += len(chunk)
                check(received <= size, 'Oversize download')
                digest.update(chunk)
                if dest is not None:
                    dest.write(chunk)
        check(received == size and digest.hexdigest() == item['sha256Checksum'],
              'Drive download checksum mismatch')


def private(item):
    identifier(item['id'])
    check(item.get('ownedByMe') is True and item.get('shared') is False
          and item.get('trashed') is False, 'Expected a private, owned Drive item')


class Archive:
    def __init__(self, drive, parent, job, key, create=False):
        self.drive, self.key = drive, key
        base = drive.api(suffix='/' + identifier(parent))
        private(base)
        check(base['id'] == parent and base['mimeType'] == FOLDER
              and base['appProperties']['job'] == job, 'Unexpected backup parent')
        self.job = 'dobooks-' + hmac.digest(key, b'folder', 'sha256').hex()[:24]
        found = [i for i in drive.listing(parent) if i['name'] == 'DoBooks']
        if not found and create:
            found.append(drive.api('POST', body=dict(name='DoBooks', parents=[parent],
                                                     mimeType=FOLDER, appProperties=dict(job=self.job))))
        check(len(found) == 1, 'Missing or ambiguous DoBooks folder')
        folder = found[0]
        private(folder)
        check(folder['parents'] == [parent] and folder['name'] == 'DoBooks'
              and folder['mimeType'] == FOLDER and folder['appProperties'] == dict(job=self.job),
              'DoBooks folder identity mismatch')
        self.folder = folder['id']
        self.items = {}
        for item in drive.listing(self.folder):
            if item.get('appProperties', {}).get('job') != self.job:
                continue
            check(item['name'] not in self.items, 'Duplicate backup object')
            self.items[item['name']] = item

    def proof(self, item):
        values = [self.job, self.folder, item['id'], item['name'], item['size'], item['sha256Checksum']]
        return hmac.digest(self.key, json.dumps(values).encode(), 'sha256').hex()

    def validate(self, item, name, verified=True):
        private(item)
        check(item['parents'] == [self.folder] and item['name'] == name
              and item['mimeType'] == BINARY and item['appProperties']['job'] == self.job
              and int(item['size']) > 0 and backup.SHA.fullmatch(item['sha256Checksum']),
              'Invalid Drive object')
        if verified:
            check(hmac.compare_digest(item['appProperties'].get('verified', ''), self.proof(item)),
                  'Drive receipt mismatch')
        return item

    def put(self, name, src, expected):
        size = os.fstat(src.fileno()).st_size
        check(src.read(len(AGE)) == AGE, 'Refusing non-age file')
        src.seek(0)
        item = self.items.get(name)
        if item is None:
            meta = dict(name=name, mimeType=BINARY, parents=[self.folder], appProperties=dict(job=self.job))
            item = self.drive.upload(meta, src, size)
        self.validate(item, name, verified=False)
        check(item['sha256Checksum'] == expected and int(item['size']) == size,
              'Unexpected Drive object contents')
        if 'verified' in item['appProperties']:
            self.validate(item, name)
            return False
        # A previous interruption may have left a complete file without a receipt.
        self.drive.download(item)
        props = dict(job=self.job, verified=self.proof(item))
        ready = self.drive.api('PATCH', '/' + item['id'], dict(appProperties=props))
        check(ready['id'] == item['id'], 'Drive object changed')
        self.items[name] = self.validate(ready, name)
        return True

    def latest(self, requested=None):
        names = sorted(name[:-4] for name, item in self.items.items()
                       if name.endswith('.age') and backup.SNAPSHOT.fullmatch(name[:-4])
                       and 'verified' in item['appProperties'])
        check(names and (not requested or requested in names), 'No matching completed snapshot')
        return requested or names[-1]

    def fetch(self, name, dest, expected=None):
        check(name in self.items, 'Missing Drive object')
        item = self.validate(self.items[name], name)
        if expected:
            check(item['sha256Checksum'] == expected, 'Referenced object mismatch')
        if dest is not None:
            with dest.open('xb') as output:
                self.drive.download(item, output)
        return int(item['size'])


def freshness(name, max_hours):
    check(backup.SNAPSHOT.fullmatch(name), 'Invalid snapshot name')
    stamp = dt.datetime.strptime(name.split('-')[1], '%Y%m%dT%H%M%S%fZ').replace(tzinfo=dt.timezone.utc)
    age = dt.datetime.now(dt.timezone.utc) - stamp
    check(dt.timedelta(0) <= age < dt.timedelta(hours=max_hours), 'Stale or future snapshot')


def sources(root, stack):
    completed = backup.snapshots(root)
    check(completed, 'No completed snapshot')
    snap = completed[0]
    freshness(snap.name, 23)
    backup.regular(snap/'receipt.json')
    receipt = json.loads((snap/'receipt.json').read_bytes())
    files = []
    for plain, encrypted in receipt['objects'].items():
        check(backup.SHA.fullmatch(plain) and backup.SHA.fullmatch(encrypted), 'Invalid book digest')
        files.append((snap/(plain+'.age'), 'book-'+encrypted+'.age', encrypted))
    check(backup.SHA.fullmatch(receipt['metadata']), 'Invalid metadata digest')
    files.append((snap/'metadata.age', snap.name+'.age', receipt['metadata']))
    check({p.name for p in snap.glob('*.age')} == {p.name for p, _, _ in files},
          'Snapshot inventory mismatch')
    opened = []
    for path, name, digest in files:
        backup.regular(path)
        opened.append((name, stack.enter_context(path.open('rb')), digest))
    return opened


def send(archive, files):
    new = 0
    for name, src, expected in files:
        digest = hashlib.file_digest(src, 'sha256').hexdigest()
        check(hmac.compare_digest(digest, expected), 'Local ciphertext checksum mismatch')
        src.seek(0)
        if archive.put(name, src, expected):
            new += 1
    print(f'{files[-1][0][:-4]} | {len(files)-1} books | {new} verified by read-back | '
          f'{len(files)-new} reused', flush=True)


def upload(directory):
    import pwd
    # Open only the latest encrypted files while still able to read root's
    # snapshot directory. Drop all elevated access before any network calls.
    with contextlib.ExitStack() as stack:
        files = sources(Path('/var/backups/dobooks'), stack)
        grant, parent, job, key = credentials(directory)
        account = pwd.getpwnam('dobooks-drive')
        check(account.pw_uid > 0 and account.pw_gid > 0, 'Invalid uploader account')
        os.setgroups([])
        os.setresgid(account.pw_gid, account.pw_gid, account.pw_gid)
        os.setresuid(account.pw_uid, account.pw_uid, account.pw_uid)
        check(os.getresuid() == (account.pw_uid,)*3 and not os.getgroups(), 'Privilege drop failed')
        archive = Archive(Drive(grant), parent, job, key, create=True)
        send(archive, files)


def recover(archive, identity, age, dest=None, requested=None):
    """With no destination, check freshness, decrypt metadata and verify references only."""
    name = archive.latest(requested)
    if dest is None:
        freshness(name, 30)
    else:
        check(not dest.exists() and not dest.is_symlink(), 'Restore destination must be new')
        dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.drive-', dir=dest.parent if dest else None) as tmp:
        snap = Path(tmp)/name
        snap.mkdir(mode=0o700)
        index = snap/'metadata.age'
        count = archive.fetch(name+'.age', index)
        metadata = json.loads(subprocess.check_output([str(age), '-d', '-i', str(identity), str(index)]))
        check(metadata['schema'] == 1 and metadata['snapshot'] == name
              and 'identity.json' in metadata['state'], 'Invalid or mismatched metadata')
        seen = {}
        for entry in metadata['books']:
            plain, encrypted = entry['sha256'], entry['encrypted']
            check(backup.SHA.fullmatch(plain) and backup.SHA.fullmatch(encrypted), 'Invalid digest')
            if plain in seen:
                check(seen[plain] == encrypted, 'Conflicting reference')
                continue
            seen[plain] = encrypted
            output = snap/(plain+'.age') if dest else None
            count += archive.fetch('book-'+encrypted+'.age', output, encrypted)
        if dest:
            backup.restore(snap, dest, identity, age)
        print(f"{name} | {len(seen)} book objects | {count} encrypted bytes "
              + ('downloaded and restored' if dest else 'referenced, metadata checked'))
        return name


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, default=os.getenv('CREDENTIALS_DIRECTORY'))
    commands = parser.add_subparsers(dest='action', required=True)
    commands.add_parser('upload')
    commands.add_parser('list')
    for command in ['check', 'restore']:
        sub = commands.add_parser(command)
        sub.add_argument('--age', default='age')
        sub.add_argument('--identity', type=Path, required=True)
        if command == 'restore':
            sub.add_argument('--dest', type=Path, required=True)
            sub.add_argument('--snapshot')
    args = parser.parse_args()
    check(args.config, 'Specify a private config directory')
    if args.action == 'upload':
        upload(args.config)
        return
    grant, parent, job, key = credentials(args.config)
    archive = Archive(Drive(grant), parent, job, key)
    if args.action == 'list':
        for name, item in sorted(archive.items.items()):
            if name.endswith('.age') and backup.SNAPSHOT.fullmatch(name[:-4]) and 'verified' in item['appProperties']:
                archive.validate(item, name)
                print(name[:-4])
    elif args.action == 'check':
        recover(archive, args.identity, args.age)
    else:
        recover(archive, args.identity, args.age, args.dest, args.snapshot)


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        # Never print provider bodies, credentials, session URLs or book paths.
        reason = str(exc) if isinstance(exc, DriveError) else type(exc).__name__
        sys.exit('DoBooks Drive failed: ' + reason)
