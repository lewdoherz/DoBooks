# DoBooks 0.10.0 preview

Windows can now add a prepared book directly to a paired personal library. The preview also includes encrypted backup tools for Ubuntu and a listening review tool for Hybrid.

## Upload from Windows

1. Update the Ubuntu service or launch the standalone server with `--allow-uploads`. Enable uploads only for your personal library. Every paired device has permission to add books.
2. Open **Online library**, refresh the server and choose **Upload book**. Select a prepared .abook up to 8 GiB. Only the chosen package is sent.
3. Select the same unchanged file within 30 minutes to resume a paused or interrupted transfer. A server restart discards incomplete transfers. One device can upload at a time.
4. Refresh the library on your other devices. Existing downloads and reading positions remain available. Identical files are skipped. Conflicting editions need a distinct book ID.

The service verifies the archive checksum, package contents and library limits before publication. It has no network command to remove or replace books. The original SFTP library and the server's private upload directory are both included in the [encrypted backup procedure](deploy/ubuntu/README.md#encrypted-nightly-backups).

## Protect the library

The backup installer requires age and a file of public recipients. It takes an initial snapshot and enables a daily systemd timer at 20:35 UTC. The newest 14 successful snapshots are retained. Unchanged encrypted books can be shared between snapshots. The server stores the snapshots locally. Keep a separate copy outside the VPS, protect the recovery key and test recovery.

## Check Hybrid

[Create an offline listening session](BENCHMARK.md#listen-without-seeing-predictions) from a blank review sheet. Listen at three speeds, adjust the marker, label omissions and export a CSV for scoring. Generated HTML contains book excerpts. Keep it private.

On the two-chapter *Alice’s Adventures in Wonderland* sample described in the [0.9.0 notes](RELEASE_0.9.0.md), an assistant reviewed the 18 newly estimated words without seeing their predictions. Eight onsets could be timed. Five words were clearly missing or substituted, and five were uncertain. For the eight timed words the median absolute difference was 60 ms and the 95th percentile was 146 ms. These are small-sample, model-assisted findings. Human ratings are tracked separately. **Precision remains the default.**

## Compatibility

Android continues to play the same book format. The separate Preview APK retains its own library. The two APKs use a development signing key and Windows binaries are unsigned. Older servers can still stream and sync positions. The upload button appears after refreshing a server that supports uploads. The existing Windows profile and Android IDs are unchanged.
