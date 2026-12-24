# DoBooks 0.8.0 · build 9

## Reading on another device

Install the updated client on both devices. With the Ubuntu installation, use a fresh invite from the server for each one. Open **Online library**, enter the full line with the address and code, then select **Connect**. If you already have a saved connection, **Refresh** once so the client can learn which books support sync.

Open a book and play or seek. Close the book on the first device and open it on the second. The track and playback position follow the book. Speed, appearance and downloads remain personal to that device. The cloud icon in the reader reports sync status. Use **Book options → Download for offline use** to read without a network connection.

* Bookshelf features the most recently saved local book on compact screens.
* Reading desk adds a selection rail on tablets and PCs with enough room. The selected book shows its progress and a preview. Opening the book keeps the library alongside the text. Fullscreen hides the rail.
* A successful local save is independent of network availability. If you read offline, reopen the book online to reconcile your position. After independent changes, DoBooks asks which place to use. Deliberate rewinds are preserved. A position change on one device never moves another device during playback.
* The online catalog and local shelf remain separate. A downloaded or imported copy can sync when its manifest matches a single saved online entry. If two libraries have that book, open it from the desired online catalog.

## Server and edition compatibility

Use one personal library for one reader. All paired devices share a single position for each package revision. The Ubuntu installer enables `--sync-progress`. The Windows GUI host keeps its existing read-only behavior. The standalone binary can opt in with the same flag. Source packages remain read-only. Existing 0.7.1 clients can still browse and stream without participating in sync.

The [online library guide](REMOTE_LIBRARY.md#shared-positions) covers matching, conflict handling and the protocol. The [Ubuntu guide](deploy/ubuntu/README.md) covers installation, gateway configuration and backups. Preserve the private server state and original .abook files when moving hosts. Adding DoBooks to an existing VPS does not enroll it in an existing backup job.

## Local builds

The files in dist/0.8.0 include Windows x64, standard and Preview Android APKs for arm64 and x86_64, the standalone Windows server, the Ubuntu archive, SHA-256 checksums and matching FFmpeg source. The portable ZIP omits model weights. The unpacked Windows app on the development machine has its models. Keep all Personal files private and separate from release artifacts.

Both APKs use the same development certificate as the respective local 0.7.1 builds. The standard 0.6.0 archive has a different signer. Do not uninstall that version to resolve a mismatch. See the [signing and backup guidance](RELEASE_0.7.1.md).

## Verification

* Static analysis completed cleanly. The Flutter suite passed 135 tests with one Windows symlink case skipped. The Python suite passed 44 tests.
* An additional HTTPS test exercised two independently paired profiles, saved positions, invite reuse rejection, server restart, a ranged read and offline opening.
* Sync tests cover a real HTTP server, stale revision rejection, concurrent edits, retrying a lost response, intentional rewind, independent speeds, offline recovery and choosing either device after a conflict.
* Layout tests covered 320, 390, 800 and 1,250 logical pixels. A Samsung SM-X200 updated in place from Preview 0.7.1 to Preview 0.8.0 and showed the new Reading desk with the existing library. Windows startup and portable ZIP contents were checked.
* A live HTTPS handoff used a physical Android tablet with Preview and the production Windows profile through a Flutter test harness. A 15-second seek reached the tablet. The tablet seek back restored the original millisecond on Windows. There was no audible playback. Bluetooth routing and long battery tests remain open.
