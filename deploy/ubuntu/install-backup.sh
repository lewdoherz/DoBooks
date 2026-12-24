#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $EUID != 0 || $# != 1 ]]; then
  echo "Run sudo ./install-backup.sh /path/to/age-recipients.pub" >&2
  exit 1
fi
recipients=$(realpath -- "$1")
cd "$(dirname "$0")"
command -v age >/dev/null
command -v flock >/dev/null
test -s /var/lib/dobooks/private/identity.json
# Only public age and SSH recipient lines. Never install a decryption key.
if grep -Evq '^(age1[a-z0-9]+|ssh-ed25519 [A-Za-z0-9+/=]+( .*)?|ssh-rsa [A-Za-z0-9+/=]+( .*)?|#.*|)$' "$recipients"; then
  echo 'Expected an age public recipient file.' >&2
  exit 1
fi
printf test | age -R "$recipients" >/dev/null
install -d -m 0755 /opt/dobooks
install -d -m 0700 /var/backups/dobooks
if [[ "$recipients" != /etc/dobooks-backup.pub ]]; then
  install -m 0600 "$recipients" /etc/dobooks-backup.pub
fi
install -m 0755 backup.py /opt/dobooks/backup.py
install -m 0644 dobooks-backup.service dobooks-backup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl start dobooks-backup.service
systemctl enable --now dobooks-backup.timer
systemctl is-active dobooks-backup.timer
systemctl list-timers --no-pager dobooks-backup.timer
