#!/usr/bin/env python3
"""Local owner command. The server accepts no network request to issue codes."""
import argparse
import json
from pathlib import Path
import re
import secrets
import time


def request(config):
    root = config / 'private'
    name = root / ('invite-' + secrets.token_hex(16))
    marker = name.with_suffix('.request')
    result = name.with_suffix('.json')
    marker.touch(mode=0o600, exist_ok=False)
    try:
        for _ in range(100):
            time.sleep(0.1)
            if result.is_file():
                code = json.loads(result.read_bytes())['code']
                if not re.fullmatch('[0-9]{6}', code):
                    raise ValueError('Malformed response')
                return code
        raise TimeoutError('No reply from DoBooks')
    finally:
        marker.unlink(missing_ok=True)
        result.unlink(missing_ok=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Issue one DoBooks library invite')
    parser.add_argument('hostname', help='HTTPS hostname, for example books.example.com')
    parser.add_argument('--config', type=Path, default=Path('/var/lib/dobooks'))
    args = parser.parse_args()
    if not re.fullmatch(r'[A-Za-z0-9.-]+(:[0-9]{1,5})?', args.hostname):
        parser.error('Use a hostname without a scheme or path')
    try:
        print(args.hostname, request(args.config))
    except (OSError, KeyError, ValueError, TypeError):
        parser.exit(1, 'Could not issue invite. Check dobooks.service and run as dobooks.\n')
