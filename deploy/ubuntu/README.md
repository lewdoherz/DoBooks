# DoBooks on Ubuntu x86_64

This private setup assumes Ubuntu 24.04, systemd, Python 3, and a Caddy gateway using host networking in an existing Compose directory. The service only listens on 127.0.0.1 port 8765. DoBooks on PC, phone and tablet can all stream from it. Clients since 0.8 share a position for each book revision across all paired devices. Use this as one person's library. Downloads, playback speed and appearance stay on each device. No Windows host needs to stay running.

## Reading indexes in 0.24

During snapshot creation the server builds a compressed text and timing index for each eligible edition. The authenticated catalog advertises its version, SHA-256 digest and size. Paired clients fetch it with GET /v1/books/{id}/{revision}/reading-index. The same access and revision checks apply as for the manifest. Search terms stay on the client. The index is disposable and rebuilt from the original package on restart. No extra service, database migration, gateway route or backup change is needed. Older readers continue using the original manifest. If the snapshot budget is too small for an additional index the server still offers the original manifest.

## 1 · Before installing

Choose a dedicated DNS name such as `books.example.com` and point it at the gateway. Substitute the actual name in the commands below. Only publish an AAAA record if IPv6 reaches this gateway. Keep TCP 8765 closed externally. Use the gateway's existing HTTPS ports. Confirm this is the intended machine and that the service name, paths and local port are free before first installation.

```bash
uname -m
df -h /srv /var
sudo ss -ltn 'sport = :8765'
command -v python3
```

In 0.37.0 the server streams stored media directly from validated uploads. Budget for originals, extracted manifests, reading indexes, ZIP-compressed assets and separate backups. Books in /srv still require one snapshot in /var. Keep the private uploads directory exclusively under DoBooks control. Use the external library directory for files you manage yourself. On restart the service rebuilds its own cache. Existing book IDs, progress, invites and backup configuration need no migration.

Check **Online library → Refresh** for server free space and library cache usage. The authenticated upload catalog may report `storage.cacheBytes`, `storage.freeBytes` and `storage.reserveBytes`. Linux keeps a 2 GiB reserve. Subtract that reserve from free space when planning uploads and leave additional room for the next backup. The shared cache limit is 128 GiB by default.

## 2 · Copy and start the service

Upload just the Ubuntu tarball by SFTP to your home directory. Compare its SHA-256 against the local checksum list. From a regular login with sudo access, in a fresh directory, run the following commands. The installer creates the service account and sets the logged-in user as upload owner. It starts or restarts only DoBooks. Re-running it replaces the service files.

```bash
sha256sum DoBooks-0.12.0-ubuntu-x64.tar.gz
tar xzf DoBooks-0.12.0-ubuntu-x64.tar.gz
cd dobooks
sudo ./install.sh "$(id -un)"
sudo systemctl status dobooks --no-pager
curl -fsS http://127.0.0.1:8765/v1/info
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8765/v1/books
```

Wait for the first scan to finish. The info response should identify DoBooks and the books request should return 401. Use `sudo journalctl -u dobooks -n 40 --no-pager` if startup fails. The read-only service uses /srv/dobooks/books for input. Its private state and device registrations live in /var/lib/dobooks. Keep that directory private.

## 3 · Add one site to the shared gateway

These commands assume the Compose service is called gateway, uses host networking, has admin disabled, and bind mounts ./Caddyfile to /etc/caddy/Caddyfile. Substitute your gateway directory for ~/gateway-stack and check the actual Compose file first. The loopback upstream requires host networking. Recreating this gateway briefly affects all sites using it. Schedule that step accordingly.

```bash
cd ~/gateway-stack
sudo docker compose ps gateway
backup="Caddyfile.before-dobooks-$(date +%Y%m%d-%H%M%S)"
cp -p Caddyfile "$backup"
echo "$backup"
```

Append this site once, preserving existing blocks and global options. Do not add another authentication layer that consumes Authorization headers.

```caddyfile
books.example.com {
    reverse_proxy 127.0.0.1:8765
}
```

Validate the edited file from a new container so it sees the current bind mount. Proceed to recreation only after validation succeeds. Keep the backup filename.

```bash
sudo docker compose run --rm --no-deps -T gateway caddy validate --config /etc/caddy/Caddyfile
```

```bash
sudo docker compose up -d --no-deps --force-recreate gateway
curl -fsS https://books.example.com/v1/info
curl -s -o /dev/null -w '%{http_code}\n' https://books.example.com/v1/books
```

Allow time for DNS and certificate issuance. Expect the same public info and 401 as on loopback. Check the existing sites too. For Caddy's upstream settings see its [reverse proxy documentation](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy).

## 4 · Add books

After pairing, open **Online library → Upload book** on Windows and choose a prepared .abook. The Ubuntu unit enables `--allow-uploads` for all paired devices. The desktop command line server defaults to read-only. Transfers use the existing authenticated connection in 4 MiB chunks. One device uploads at a time. Starting with 0.27.0 the server saves confirmed chunks across restarts. The original sender can resume an unchanged package for up to 24 hours. The slot is reserved for that sender for the first 30 minutes. A replacement upload starts at zero. Incomplete files and their checkpoint are excluded from encrypted book snapshots. Use **Library tools → Transfers** to queue installed books on Windows and Android. The size limit is 8 GiB per upload. The server checks free space on Linux, validates the SHA-256 and archive, then publishes the new book in `/var/lib/dobooks/private/uploads`. Duplicate files are skipped and conflicting IDs are rejected. There is no network delete or replace operation. Remove the flag and restart to disable new uploads while keeping completed books available.

You can also transfer a file to /srv/dobooks/books via SFTP, initially as `sample.abook.partial`. Once the transfer finishes, ensure the file belongs to group dobooks and is readable by that group. The directory normally supplies the group. Rename the file to publish it.

```bash
cd /srv/dobooks/books
chmod 640 sample.abook.partial
sudo -u dobooks test -r sample.abook.partial && mv -n sample.abook.partial sample.abook
```

Use **Refresh** in DoBooks. Only top-level .abook files are indexed. For standalone EPUBs or audiobooks, import in the 0.25 reader and upload from Details. The 0.25 service filters standalone books out of legacy catalogs. Preserve the X-DoBooks-Standalone request header at your reverse proxy. Use one edition per book ID. Keep partial transfers, reading backups, credentials and raw source materials out of the catalog. Unauthenticated clients cannot upload books.

## 5 · Connect each device once

Run this command in a private SSH terminal for each device.

```bash
sudo -u dobooks /opt/dobooks/invite books.example.com
```

Copy the entire line into **Online library → Library invite** and tap **Connect**. Each invite expires in two minutes and works once. Generating another replaces the previous code. Do not include an invite in a URL, shell history or shared log. The client remembers the connection and opens a single saved library directly. Tap a title to read or choose **Book options → Download for offline use**. Test a seek, then check a downloaded title in airplane mode. Restore network access when finished.

## Progress sync

### Reading themes

Starting with 0.34.0, progress sync also lets paired readers opt in to sharing their reading style. The authenticated `POST /v1/appearance` endpoint exchanges the current revision and up to 20 named themes. The server only creates `/var/lib/dobooks/private/appearance-v1.json` after the first write. Install the new `dobooks-server` and `backup.py` together. Use the updated restore program for snapshots with themes. It also reads older snapshots. The Drive service continues to copy encrypted snapshots without changes.

### Progress and activity

The unit enables `--sync-progress`. Starting with 0.17, paired devices also exchange cumulative daily listening time for shared books and a versioned daily goal. The server keeps these in `/var/lib/dobooks/private/listening-v1.json`. Update the server and `backup.py` together. The 0.17 encrypted snapshot and restore tools include this file when present and can still restore older backups. Readers exchange track and position on book open and save. Changes made offline are checked against the server when the book reconnects. If two readers changed position independently, choose which place to keep on reopening. Back up /var/lib/dobooks securely to preserve positions and registrations. Replacing a book package creates a separate server position for the new revision. The original .abook files stay read-only.

On 0.12 and later, the same flag also shares bookmarks, highlights and notes with all devices paired to this library. Update both the server and the installed `backup.py` to include `passages-<revision>.json` in encrypted snapshots. Keep the existing configuration and registration directories. An older client can keep using progress sync.

On 0.14.0 the flag also shares [book details and collections](../../REMOTE_LIBRARY.md#book-details-and-collections) with paired devices. To upgrade from 0.12, verify a fresh encrypted backup, keep a rollback copy of the original server and backup script, install the new `dobooks-server` and `backup.py` into `/opt/dobooks` and restart `dobooks.service`. Existing registrations, service flags, gateway and timers can stay in place. Use the updated backup script for both save and restore so `details-<revision>.json` records and custom cover images are included. Confirm both backup jobs and restore to a separate directory after upgrading.

## Encrypted nightly backups

Install `age` on Ubuntu. On a trusted recovery machine, create a dedicated key with `age-keygen -o recovery.key` or use a protected existing recovery key. Keep the secret on the recovery machine and store a second copy securely elsewhere. Transfer only the public recipient file to the server. Each line should contain a public age recipient or an SSH public key.

```bash
sudo ./install-backup.sh /absolute/path/recipients.pub
sudo systemctl list-timers dobooks-backup.timer
sudo journalctl -u dobooks-backup.service -n 10 --no-pager
```

The installer makes the first encrypted snapshot and enables the timer at 20:35 UTC every day. A missed run is caught up at boot. The service keeps 14 completed snapshots under `/var/backups/dobooks`, including the source packages, uploaded books, server identity, registrations, reading positions and saved passages. Incomplete uploads, pairing requests, logs and regenerated caches are excluded. Unchanged books use hard links to checked encrypted objects when recipients are unchanged. Each snapshot directory is complete. Rotation is performed only after the next snapshot is written. Check unit failures and disk capacity regularly.

These snapshots reside on the same VPS. Copy a complete dated directory to a separate trusted machine to protect against disk or server loss. Preserve the directory name. Its contents include encrypted books and encrypted metadata with checksums. Never upload a decryption key to the server.

### Restore drill

Use the included Python script on a trusted recovery machine with Python 3.11+ and age on PATH. Specify the dated directory and a destination that does not exist. The script checks decrypted book hashes before publishing the restored directory. Keep decrypted contents private.

```bash
python3 backup.py restore /path/to/dobooks-TIMESTAMP-ID --identity /secure/recovery.key --dest /private/new-restore
```

For a real restore, stop DoBooks, preserve existing data for rollback and restore the verified `books/` to `/srv/dobooks/books` and `private/` to `/var/lib/dobooks/private`. Restore the configured upload owner's group-readable originals and restrict private data to the dobooks user. Restart DoBooks and check that a previously paired reader can open a title and see its position. Restoring an older identity can also restore revoked device access. Revoke and pair again if needed.

## Optional Google Drive backup

This integration uses an existing, private Drive backup account and a preconfigured parent folder. It creates a dedicated **DoBooks** child. The other jobs and folders keep their own schedules. The server requires Python 3.11+ and the local backup service above. Run the install from this source directory after making a current local backup.

```bash
sudo systemctl start dobooks-backup.service
sudo bash install-drive.sh /etc/your-existing-private-drive-job
systemctl list-timers dobooks-drive.timer
sudo journalctl -u dobooks-drive.service -n 15 --no-pager
```

The settings directory must be root-only on the VPS. Keep a private copy on the recovery machine. It must contain these three files.

* `rclone.conf` contains a single Google Drive remote with its own client ID, client secret and refresh token. The granted scope must be exactly `drive.file`. The same app must have access to the parent. No rclone executable is required.
* `job.json` supplies `base`, the private parent folder ID, and `job`, the matching value of the parent's `appProperties.job`.
* `mac.key` contains 32 random bytes used to derive the DoBooks receipt key. Keep these settings out of version control. Retain the original receipt key and parent settings for recovery even when changing accounts.

The installer links `/etc/dobooks-drive` to the existing settings directory. The service opens the latest completed snapshot and drops to a dedicated system account before contacting Google. Only age ciphertext leaves the VPS. Drive filenames reveal backup times and ciphertext hashes. Sizes and reuse are visible. Titles, original names, registrations and positions are encrypted. The age decryption identity stays off the VPS.

The persistent timer runs at 21:05, 22:35 and 00:05 UTC. The last two runs recheck the inventory and retry missing work. Sources must be less than 23 hours old. Uploads use 8 MiB chunks. New files are downloaded in full, checked against their SHA-256 hashes and given signed receipts. The encrypted index is published last. A retry can verify an already uploaded file or restart an incomplete transfer. Unchanged book objects are reused by ciphertext hash. Changing age recipients or re-encrypting an object creates a new copy.

Drive storage is append-only for this job. It does not mirror local rotation or remove previous books. Monitor quota and retain all book objects referenced by historical indexes. The off-site copy includes the same data as the local snapshot. Keep the recovery identity, Drive credentials and receipt key separately available in case the server or PC is lost.

### Restore directly from Drive

Use the matching `drive_backup.py` and `backup.py` on a trusted recovery machine. `list` shows signed indexes. `check` decrypts the latest recent index and checks signed Drive references without fetching the books. `restore` downloads all referenced ciphertext into fresh temporary storage, verifies it, decrypts and checks all books before publishing a new directory. Allow room for both the encrypted and recovered library. Pass `--snapshot NAME` to select an older snapshot. The default is the newest verified index.

```bash
python3 drive_backup.py --config /private/drive list
python3 drive_backup.py --config /private/drive check --identity /private/recovery.key
python3 drive_backup.py --config /private/drive restore --identity /private/recovery.key --dest /private/new-restore
```

Follow the restore instructions above to return a verified copy to service. To disable future uploads, run `sudo systemctl disable --now dobooks-drive.timer`. This leaves the remote data and local backup timer intact.

Run offline tests with `python3 -m unittest test_backup test_drive_backup` in this directory with `age` and `age-keygen` on PATH.

## Maintenance and rollback

* Check logs with `sudo journalctl -u dobooks -n 40 --no-pager`. If the catalog is empty, check the file suffix, group read permission and disk space.
* To invalidate all registered devices, stop the service, then run the executable in the foreground as shown below. After it reports that it is listening, type `stop` and press Enter. Restart with `sudo systemctl start dobooks`. Issue a new invite for each remaining device. Downloaded copies stay on those devices.

```bash
sudo systemctl stop dobooks
sudo -u dobooks /opt/dobooks/dobooks-server --library /srv/dobooks/books --config /var/lib/dobooks --bind 127.0.0.1 --port 8765 --revoke-clients
```

* To undo the gateway change, restore the saved Caddyfile in ~/gateway-stack if no one has since edited it, or remove just the DoBooks block. Repeat validation and the gateway-only recreation. Remove the new DNS record if no longer needed. Run `sudo systemctl disable --now dobooks` to stop and disable the library. Keep /srv/dobooks/books and /var/lib/dobooks intact.
* To update, retain the previous archive, back up books and private state securely while stopped, and run the new installer with the same upload owner. Check local and public endpoints again. Reinstall the previous archive if rollback is needed and its state format is compatible.

### Device handoff

With the 0.18 server and `--sync-progress`, paired clients can see the device category and server save time for the most recent position of a shared edition. Upgrade the DoBooks binary in place and keep the private state directory. No changes to the proxy, credentials or backup format are needed. Test a restore before replacing the running binary. When testing several deployments close together, check the backup unit's start limit before requesting extra manual snapshots.

### Up Next and reading status

Upgrade the DoBooks server and the backup helper together for 0.19.0. Keep the existing private state directory, pairing records and `--sync-progress` option. The new server writes queue positions, statuses, ratings and finish dates to `plan-<revision>.json` beside the existing progress records. The updated backup helper includes and restores these files. Snapshots created before this feature remain usable. Verify a fresh backup and restore it to an empty directory before relying on the new backup. Existing devices can stay paired and the proxy needs no changes.

## Sync independent ebook positions

Install the 0.21.0 DoBooks server to share text locations. Keep the same library, configuration directory, credentials and `--sync-progress` flag. Existing pairings and reverse proxy settings remain valid. Before upgrading, verify a current backup with a restore into a separate empty directory. Replace the service binary using the upgrade instructions above and restart only the DoBooks service.

Check that the paired library catalog advertises `textPlaces: 1`. Open a test book in Read, turn a page, then reopen the same edition on a second client. It should show the same passage while its audio position stays unchanged. The 0.19 and later backup helpers already include the plan files that hold these locations. Keep the backup helper from the current release when upgrading older installations.

## Reading activity in 0.22

Install the 0.22.0 server with the existing state directory and `--sync-progress` setting. The paired catalog then advertises `activity: 1`. No new ports or credentials are needed. The same backup job covers activity and ebook locations in the existing listening and plan files. Verify a fresh backup and an isolated restore before replacing the executable. Restart only DoBooks.

To check an upgrade, open a sample edition on two paired devices. Change its reading position on one device and wait for the prompt on the other. Choose Continue and verify that the audiobook position stayed unchanged. Check the combined and reading totals after reconnecting. A repeat refresh should leave the accumulated time unchanged while the reader is closed.
