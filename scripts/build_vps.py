"""Build a private Ubuntu x86_64 DoBooks installation archive using Dart."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
from urllib.request import url2pathname


ROOT = Path(__file__).resolve().parents[1]
SERVER = ROOT / 'server'
DEPLOY = ROOT / 'deploy/ubuntu'


def package(binary, out, sdk):
    data = binary.read_bytes()
    if data[:6] != b'\x7fELF\x02\x01' or data[18:20] != b'\x3e\x00':
        raise ValueError('Expected a 64-bit Linux x86_64 executable')
    items = {'dobooks-server': (data, 0o755)}
    for name in ['dobooks.service', 'Caddyfile.example', 'invite.py', 'install.sh', 'README.md',
                 'dobooks-backup.timer', 'dobooks-backup.service', 'backup.py', 'install-backup.sh',
                 'dobooks-drive.timer', 'dobooks-drive.service', 'drive_backup.py', 'install-drive.sh']:
        payload = (DEPLOY/name).read_text(encoding='utf-8').encode()
        items[name] = payload, 0o755 if name.endswith(('.sh', '.py')) else 0o644
    config = json.loads((SERVER/'.dart_tool/package_config.json').read_bytes())
    items['licenses/dart-sdk.txt'] = (sdk/'LICENSE').read_bytes(), 0o644
    for pkg in config['packages']:
        if pkg['name'] == 'audiosubs_library_server':
            continue
        if not pkg['rootUri'].startswith('file:'):
            raise ValueError('Expected packages in the local Pub cache')
        folder = Path(url2pathname(pkg['rootUri'][5:]))
        items[f'licenses/{folder.name}.txt'] = (folder/'LICENSE').read_bytes(), 0o644
    with tarfile.open(out, 'w:gz') as archive:
        for filename, (payload, mode) in items.items():
            info = tarfile.TarInfo('dobooks/' + filename)
            info.mode = mode
            info.size = len(payload)
            archive.addfile(info, io.BytesIO(payload))
    with tarfile.open(out) as archive:
        for filename, (payload, mode) in items.items():
            item = archive.getmember('dobooks/' + filename)
            if item.mode != mode or archive.extractfile(item).read() != payload:
                raise ValueError('Archive verification failed')
    print(hashlib.sha256(out.read_bytes()).hexdigest(), out.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sdk', type=Path, help='Dart SDK root if dart is a wrapper')
    parser.add_argument('--offline', action='store_true')
    args = parser.parse_args()
    dart = Path(shutil.which('dart') or 'dart').resolve()
    sdk = args.sdk or dart.parents[1]
    if not (sdk/'LICENSE').exists():
        sdk = dart.parent/'cache/dart-sdk'
    version = re.search(r'^version: (\d+\.\d+\.\d+)', (SERVER/'pubspec.yaml').read_text(), re.M)[1]
    if not re.search(r'^version: '+re.escape(version)+r'(?:\+|$)', (ROOT/'pubspec.yaml').read_text(encoding='utf8'), re.M):
        parser.error('Client and service versions differ')
    build = ROOT/'build/library_server'
    dist = ROOT/'dist'/version
    build.mkdir(parents=True, exist_ok=True)
    dist.mkdir(parents=True, exist_ok=True)
    target = build/'dobooks-server'
    subprocess.run([dart, 'pub', 'get', '--enforce-lockfile'] + (['--offline'] if args.offline else []),
                   cwd=SERVER, check=True)
    subprocess.run([dart, 'compile', 'exe', 'bin/library_server.dart', '--target-os=linux',
                    '--target-arch=x64', '-o', target], cwd=SERVER, check=True)
    package(target, dist/f'DoBooks-{version}-ubuntu-x64.tar.gz', sdk)


if __name__ == '__main__':
    main()
