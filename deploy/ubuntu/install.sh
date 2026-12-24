#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $EUID != 0 || $(uname -m) != x86_64 || $# != 1 ]]; then
  echo "Run sudo ./install.sh UPLOAD_USER on Ubuntu x86_64." >&2
  exit 1
fi
id -- "$1" >/dev/null
if ! id dobooks >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/dobooks --shell /usr/sbin/nologin dobooks
fi
install -d -m 0755 -o root -g root /opt/dobooks /srv/dobooks
install -d -o "$1" -g dobooks -m 2750 /srv/dobooks/books
install -m 0755 dobooks-server /opt/dobooks/dobooks-server.new
/opt/dobooks/dobooks-server.new --help >/dev/null
install -m 0755 invite.py /opt/dobooks/invite
install -m 0644 dobooks.service /etc/systemd/system/dobooks.service
mv -f /opt/dobooks/dobooks-server.new /opt/dobooks/dobooks-server
systemctl daemon-reload
systemctl enable dobooks.service
systemctl restart dobooks.service
systemctl is-active dobooks.service
