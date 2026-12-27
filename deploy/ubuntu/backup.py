#!/usr/bin/env python3
"""Encrypted DoBooks snapshots. Restore only into a fresh directory."""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import subprocess
import tempfile


SNAPSHOT = re.compile(r"dobooks-\d{8}T\d{12}Z-[0-9a-f]{8}")
RECORD = re.compile(r"(?:position|passages|details|plan)-[0-9a-f]{64}\.json")
SHA = re.compile(r"[0-9a-f]{64}")
RESERVE = 2 * 1024**3


def check(value, message):
    if not value:
        raise ValueError(message)


def hash_file(path):
    h = hashlib.sha256()
    with path.open('rb') as src:
        for data in iter(lambda: src.read(1024*1024), b''):
            h.update(data)
    return h.hexdigest()


def regular(path):
    info = path.lstat()
    check(stat.S_ISREG(info.st_mode), "Expected a regular file")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def original_files(library, private):
    files = {}
    for category, folder in [('books', library), ('uploads', private/'uploads')]:
        if category == 'uploads' and not folder.exists():
            continue
        check(folder.is_dir() and not folder.is_symlink(), 'Invalid book directory')
        for path in sorted(folder.iterdir()):
            if path.suffix.lower() == '.abook':
                files[category, path.name] = (path, regular(path))
    return files


def read_state(private):
    check(private.is_dir() and not private.is_symlink(), 'Missing private state')
    data = {}
    for path in sorted(private.iterdir()):
        if path.name == 'listening-v1.json':
            check(0 < regular(path)[2] <= 8388608, 'Invalid listening history size')
        elif path.name in ('identity.json', 'appearance-v1.json') or RECORD.fullmatch(path.name):
            check(0 < regular(path)[2] <= (524288 if path.name.startswith(("passages-", "details-")) else 65536), 'Invalid private record size')
        else:
            continue
        raw = path.read_bytes()
        check(isinstance(json.loads(raw), dict), 'Invalid private record')
        data[path.name] = base64.b64encode(raw).decode('ascii')
    check('identity.json' in data, 'No identity available to back up')
    return data


def encrypt(age, recipients, target, source=None, data=None):
    args = [str(age), '-R', str(recipients), '-o', str(target)]
    if source is not None:
        args.append(str(source))
    subprocess.run(args, input=data, check=True)
    check(regular(target)[2] > 0, 'Empty encrypted object')


def snapshots(root):
    return sorted((p for p in root.iterdir()
                   if SNAPSHOT.fullmatch(p.name) and p.is_dir() and not p.is_symlink()),
                  key=lambda p: p.name, reverse=True)


def save(library, private, root, recipients, age='age', keep=14):
    check(1 <= keep <= 365, 'Invalid retention')
    check(regular(recipients)[2] > 0, 'Missing public recipients')
    recipient_id = hash_file(recipients)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    check(not root.is_symlink(), 'Invalid backup root')
    if os.name != 'nt':
        check(root.stat().st_mode & 0o077 == 0, 'Backup root must be private')
    prior = snapshots(root)
    previous = prior[0] if prior else None
    reuse = {}
    if previous:
        try:
            receipt = json.loads((previous/'receipt.json').read_bytes())
            if receipt['recipients'] == recipient_id:
                reuse = receipt['objects']
        except (OSError, KeyError, ValueError, TypeError):
            pass
    name = datetime.now(timezone.utc).strftime('dobooks-%Y%m%dT%H%M%S%fZ-') + secrets.token_hex(4)
    temp = Path(tempfile.mkdtemp(prefix='.pending-', dir=root))
    reused = 0
    try:
        # Refuse to advance retention if the identity or existing state is unreadable.
        read_state(private)
        files = original_files(library, private)
        objects, books = {}, []
        for (category, filename), (path, identity) in files.items():
            digest = hash_file(path)
            if digest not in objects:
                object_name = digest + '.age'
                dest = temp/object_name
                linked = False
                if previous and isinstance(reuse, dict) and digest in reuse:
                    old = previous/object_name
                    try:
                        if regular(old)[2] > 0 and hash_file(old) == reuse[digest]:
                            os.link(old, dest)
                            linked = True
                            reused += 1
                    except OSError:
                        pass
                if not linked:
                    check(shutil.disk_usage(root).free > identity[2]*1.01 + RESERVE,
                          'Insufficient backup storage')
                    encrypt(age, recipients, dest, source=path)
                objects[digest] = hash_file(dest)
            books.append(dict(folder=category, name=filename, sha256=digest,
                              bytes=identity[2], encrypted=objects[digest]))
        check(files == original_files(library, private), 'Book files changed during backup')
        state = read_state(private)
        check(state == read_state(private), 'Private records changed during backup')
        payload = dict(schema=1, snapshot=name, state=state, books=books)
        index = temp/'metadata.age'
        encrypt(age, recipients, index, data=json.dumps(payload).encode())
        check(recipient_id == hash_file(recipients), 'Recipients changed during backup')
        receipt = dict(metadata=hash_file(index), objects=objects, recipients=recipient_id)
        (temp/'receipt.json').write_text(json.dumps(receipt), encoding='utf-8')
        temp.rename(root/name)
    finally:
        if temp.exists():
            shutil.rmtree(temp)
    # Only completed directories in our namespace count toward retention.
    for old in prior[keep-1:]:
        if (old/'receipt.json').is_file() and (old/'metadata.age').is_file():
            shutil.rmtree(old)
    print(f'{name} · {len(books)} books, {reused} reused, {len(state)-1} reading records')
    return root/name


def restore(snapshot, dest, identity, age='age'):
    check(not dest.exists() and not dest.is_symlink(), 'Restore destination must be new')
    regular(snapshot/'metadata.age')
    metadata = json.loads(subprocess.check_output(
        [str(age), '-d', '-i', str(identity), str(snapshot/'metadata.age')]))
    check(metadata['schema'] == 1 and metadata['snapshot'] == snapshot.name, 'Wrong snapshot')
    dest.parent.mkdir(parents=True, exist_ok=True)
    temp = Path(tempfile.mkdtemp(dir=dest.parent, prefix='.restore-'))
    try:
        private = temp/'private'
        for folder in [temp/'books', private, private/'uploads']:
            folder.mkdir(mode=0o700)
        check('identity.json' in metadata['state'], 'Missing identity')
        for filename, data in metadata['state'].items():
            check(filename in ('identity.json', 'listening-v1.json', 'appearance-v1.json') or RECORD.fullmatch(filename), 'Invalid state name')
            raw = base64.b64decode(data, validate=True)
            check(isinstance(json.loads(raw), dict), 'Invalid state record')
            (private/filename).write_bytes(raw)
        for book in metadata['books']:
            filename, digest = book['name'], book['sha256']
            check(book['folder'] in ('books', 'uploads') and SHA.fullmatch(digest)
                  and not re.search(r'[/\\:\x00-\x1f]', filename)
                  and filename.lower().endswith('.abook'), 'Invalid book name')
            encrypted = snapshot/(digest+'.age')
            check(regular(encrypted)[2] > 0 and hash_file(encrypted) == book['encrypted'],
                  'Missing or corrupt book ciphertext')
            path = (temp/'books' if book['folder']=='books' else private/'uploads')/filename
            check(not path.exists(), 'Duplicate book path')
            subprocess.run([str(age), '-d', '-i', str(identity), '-o', str(path), str(encrypted)], check=True)
            check(regular(path)[2] == book['bytes'] and hash_file(path) == digest,
                  'Restored book checksum mismatch')
        temp.rename(dest)
    finally:
        if temp.exists():
            shutil.rmtree(temp)
    print(f"Verified {len(metadata['books'])} books, {len(metadata['state'])-1} reading records and identity")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--age', default='age')
    commands = parser.add_subparsers(dest='action', required=True)
    backup = commands.add_parser('save')
    backup.add_argument('--books', type=Path, default=Path('/srv/dobooks/books'))
    backup.add_argument('--private', type=Path, default=Path('/var/lib/dobooks/private'))
    backup.add_argument('--root', type=Path, default=Path('/var/backups/dobooks'))
    backup.add_argument('--recipients', type=Path, default=Path('/etc/dobooks-backup.pub'))
    backup.add_argument('--keep', type=int, default=14)
    extract = commands.add_parser('restore')
    extract.add_argument('snapshot', type=Path)
    extract.add_argument('--identity', type=Path, required=True)
    extract.add_argument('--dest', type=Path, required=True)
    args = parser.parse_args()
    if args.action == 'save':
        save(args.books, args.private, args.root, args.recipients, args.age, args.keep)
    else:
        restore(args.snapshot, args.dest, args.identity, args.age)


if __name__ == '__main__':
    main()
