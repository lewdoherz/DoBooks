"""Package the built Windows release tree or verify a ZIP against that tree."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
RELEASE = ROOT/'build/windows/x64/runner/Release'


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-only', action='store_true')
    parser.add_argument('--release-tree', type=Path, default=RELEASE)
    parser.add_argument('--output', type=Path, help='Destination with matching corresponding-source ZIP')
    args = parser.parse_args()
    release = args.release_tree.resolve()
    version = re.search(r'^version: (\d+\.\d+\.\d+)', (ROOT/'pubspec.yaml').read_text(encoding='utf8'), re.M)[1]
    dist = args.output or ROOT / 'dist' / version
    name = f'DoBooks-{version}-windows-x64'
    archive = dist / (name + '.zip')
    sums = dist / (name + '.SHA256SUMS.txt')
    runtime = release / 'preparation_runtime'
    manifest = json.loads((runtime / '_internal/THIRD-PARTY-LICENSES/manifest.json').read_bytes())
    if manifest['application']['version'] != version or manifest['application']['name'] != 'DoBooks':
        parser.error('Rebuild the application and notices before packaging')
    source = next(c['source_release'] for c in manifest['components'] if c.get('source_release'))
    filename = f'DoBooks-{version}-ffmpeg-lgpl-source.zip'
    if source['url'] != f'https://github.com/lewdoherz/DoBooks/releases/download/v{version}/{filename}':
        parser.error('Incorrect release location in component notices')
    if source['filename'] != filename or digest(dist/filename) != source['sha256']:
        parser.error('Missing or incorrect source archive')
    for src, dst in [('libri/LICENSE', 'Libri-MIT.txt'), ('NOTICE.txt', 'NOTICE.txt')]:
        if digest(ROOT/'worker/fast'/src) != digest(runtime/'fast'/dst):
            parser.error('Incorrect Fast attribution')
    java_notice = (runtime/'fast/TEMURIN-SOURCE.txt').read_text(encoding='ascii')
    java_source = 'OpenJDK21U-jdk-sources_21.0.13.1_2.tar.gz'
    java_hash = '427e3eaec042f61c93258b5a42c86f3ddbad45a2ba95132dd4a3e3c07414bc8c'
    if (f'https://github.com/lewdoherz/DoBooks/releases/download/v{version}/{java_source}' not in java_notice
            or java_hash not in java_notice or not (dist/java_source).is_file()
            or digest(dist/java_source) != java_hash):
        parser.error('Missing or incorrect Temurin source archive or notice')
    files = {}
    for path in sorted(release.rglob('*')):
        if not path.is_file():
            continue
        rel = path.relative_to(release)
        if path == runtime/'_internal/certifi/cacert.pem' and b'PRIVATE KEY' not in path.read_bytes():
            files['DoBooks/' + rel.as_posix()] = path
            continue
        if (rel.parts[0].lower() in ('models', 'personal', 'books', 'remote-library', 'progress', 'sync') or path.suffix.lower() in
                ('.abook', '.epub', '.mobi', '.m4b', '.jks', '.keystore', '.pem', '.key', '.pfx') or path.is_symlink()):
            parser.error(f'Unexpected file in release tree: {rel}')
        files['DoBooks/' + rel.as_posix()] = path
    if 'DoBooks/audiosubs_reader.exe' not in files:
        parser.error('Build the Windows application first')
    if not args.verify_only:
        if archive.exists() or sums.exists():
            parser.error('Output already exists. Verify it or move the previous build first.')
        with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED, compresslevel=1, allowZip64=True) as z:
            for member, path in files.items():
                z.write(path, member)
    records = []
    with zipfile.ZipFile(archive) as z:
        if sorted(z.namelist()) != sorted(files):
            parser.error('Wrong ZIP contents')
        for member, path in files.items():
            expected = digest(path)
            with z.open(member) as stream:
                if hashlib.file_digest(stream, 'sha256').hexdigest() != expected:
                    parser.error(f'Checksum mismatch for {member}')
            records.append(f'{expected}  {member}\n')
    content = ''.join(records)
    if args.verify_only:
        if sums.read_text(encoding='utf8') != content:
            parser.error('Bundle manifest differs')
    else:
        sums.write_text(content, encoding='utf8', newline='\n')
    print('Verified', len(files), 'files in', archive.name)


if __name__ == '__main__':
    main()
