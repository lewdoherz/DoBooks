#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $EUID != 0 || $# != 1 ]]; then
  echo "Run sudo bash install-drive.sh /path/to/private-drive-settings" >&2
  exit 1
fi
config=$(realpath -e -- "$1")
cd "$(dirname "$0")"
test -s /opt/dobooks/backup.py
systemctl is-enabled --quiet dobooks-backup.timer
for file in job.json mac.key rclone.conf; do
  test -s "$config/$file"
done
# Keep using the existing job's credentials in place, including future rotations.
if [[ ! -e /etc/dobooks-drive && ! -L /etc/dobooks-drive ]]; then
  ln -s -- "$config" /etc/dobooks-drive
fi
test "$(realpath -e /etc/dobooks-drive)" = "$config"
if ! id dobooks-drive >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin dobooks-drive
fi
test "$(id -u dobooks-drive)" != 0
test "$(id -gn dobooks-drive)" = dobooks-drive
install -m 0755 drive_backup.py /opt/dobooks/drive_backup.py
install -m 0644 dobooks-drive.service dobooks-drive.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now dobooks-drive.timer
systemctl start dobooks-drive.service
systemctl list-timers --no-pager dobooks-drive.timer
