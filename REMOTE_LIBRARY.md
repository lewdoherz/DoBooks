# DoBooks online library

For an always-on personal server, use the [Ubuntu setup guide](deploy/ubuntu/README.md). The PC and Android clients accept one HTTPS invite per device. A single saved library opens automatically. The Ubuntu unit enables position sync. The Windows GUI host and legacy servers keep local-only behavior.

## The unified shelf

After the first connection, return to **Bookshelf** or **Reading desk**. A saved catalog appears even when the server is unreachable. Select **Stream** for a remote book or **Download** to keep a copy. **On device** means local only. **Available offline** means a matching local copy and an online entry share one card. Search accepts a combination of title, author, narrator, series and collection terms. Filter by availability, favorites or reading progress. Sort by title, author or series, or keep the current book first.

A downloaded or imported edition needs a matching book ID and manifest digest from exactly one source to merge. Ambiguous sources stay separate. A different edition using the same ID needs a unique ID to coexist on this device. A legacy host without a digest cannot confirm the match. Use **Online library** for connections, uploads and removing local copies.

## Book details and collections

Version 0.28.0 adds **Editions**. The server advertises `editionLinks: 1` for books with progress sync enabled. A link is a random group ID in the existing versioned book details. Each edition synchronizes separately. Devices need access to the corresponding editions to see them together. The link itself contains no file paths, quotes or credentials. Links are also included in reading backups with book details.

Older clients can edit supported fields on a 0.28.0 server without removing a link. On older servers, a linked edition keeps pending details on the device until the server supports links or the edition is unlinked. A position copy uses the existing destination reading plan or audio position. Conflicting edits still require review.

On 0.14.0, the shelf saves presentation edits in a separate record for each edition. It does not rewrite the package. The original title and author remain searchable. Local books can be edited offline. A local edit can also sync when a matching edition becomes available online.

**Every paired device with a compatible client can see and edit these details**, including favorites, names, collections, narrator, series, volume and cover. Start the 0.14.0 server with `--sync-progress` to enable this. Older servers still support their existing features. The shelf keeps edits locally while the server lacks support or is unavailable. A different edition, an unverified match or an ambiguous pairing does not sync edits automatically.

The catalog advertises `detailsVersion` per supported book. On shelf refresh, compatible clients exchange changed records at `GET` or `POST /v1/books/{id}/{revision}/details`. Covers travel in these records, outside the catalog. Conflicting edits to one edition require a choice in **Edit book details**. **Use online** takes the server copy. **Keep this device** submits the device copy against the latest seen version. This choice replaces the entire details record, including the cover and collection memberships. A collection is derived from each book’s memberships, so a multi-book change can appear in stages.

Images are limited to 16 MiB, 32 megapixels and 16,384 pixels per side. The app stores a PNG of up to 480 × 720 pixels and 320 KiB. Each book can belong to 64 collections. The portable reading backup has a 32 MiB limit and includes these edits without connection credentials. A restore replaces details for the editions listed and queues those changes for sync. Older backups without this section leave existing details alone.

## Desktop uploads

The Ubuntu service advertises `uploads: 1` only in its authenticated catalog when `--allow-uploads` is enabled. Every device paired to that personal library can add books. Windows exposes the file picker. Other active shelves from version 0.11 onward pick up additions automatically. One paired device at a time can upload an .abook up to 8 GiB. Version 0.27.0 checkpoints each flushed chunk and recovers it on restart. An interrupted upload can resume for up to 24 hours from its last saved chunk. The sending device reserves the slot for 30 minutes. Afterwards another paired device can start its own upload from zero. Starting a different upload on the same device can also replace the partial package. Only the original owner can append to a transfer. A server older than 0.27.0 keeps unfinished transfers for 30 minutes and discards them at restart. Books already published cannot be removed or overwritten through this interface. A new edition needs a new book ID.

On Windows, **Library tools → Upload new preparations to …** selects one upload-enabled server. The preference starts off and is tied to that connection, server identity and address. Only newly prepared pairs are sent automatically unless you also select **Include standalone imports**. Existing titles and manually imported prepared packages stay local until explicitly uploaded. The separate **Import and upload** action and each watched folder’s destination are independent of this preference.

**Library tools → Transfers** on Windows and Android publishes installed EPUBs, audiobooks and paired editions. Upload requests are stored locally with the book ID, original manifest digest, title and destination fingerprint. They contain no pairing token. A removed or changed destination requires a new selection. Retry delays for a busy server or lost connection are 10, 20, 40 and 80 seconds. The app rechecks the catalog before resending. When progress sync is off the server omits the manifest digest, so an occupied ID is marked unverified.

The library reconstructs one deterministic package at a time from the installed manifest and media. Original manifest bytes are preserved for synchronization. Settings, queue state and local history stay outside the package. Devices with progress sync exchange reading data separately. **Online library → Upload book** remains a direct Windows transfer of an existing package. Re-select the same unchanged file to resume a direct transfer.

Existing SFTP sources stay read-only. Completed uploads are stored under the private server state. The [nightly backup instructions](deploy/ubuntu/README.md#encrypted-nightly-backups) cover both locations.

## Shared positions

Use `--sync-progress` only for one person's devices. Every paired device can read and change that person's position. The flag is off by default for standalone hosts. Older clients can still browse the catalog. The separate TV app does not sync positions.

The authenticated catalog advertises `syncManifest`, the SHA-256 of book.json. A streamed book uses the chosen connection and revision. A local copy automatically links through the saved catalog only when its ID and manifest match one sync-enabled library. Use the connection status on the shelf to check for changes immediately. With multiple matches, open the book from the intended library.

The 0.11 shelf refreshes on startup, on return from the reader or connection manager, on app resume and every 45 seconds while in the foreground. Each pass checks the current book and up to 24 eligible titles in rotation, three at a time. Online-only positions are previews until the reader validates the tracks. The shelf does not open audio streams. Devices do not need synchronized clocks. Speed and appearance remain device preferences.

The client also checks the stored position when opening the reader. Local progress saves first. During playback DoBooks saves approximately every five seconds and on seek, pause and close. A fresh open compares local progress against the last acknowledged position and requests the server's current value. A failed upload of a reading position retries during the open session. The shelf can also reconcile offline reading after reconnecting or restarting. Competing edits keep both places until the next open prompts for a choice. Rewinds work. No remote change moves the playhead in a running session. Close the reader on the first device and open it on the second to hand off.

The authenticated endpoint is `GET` or `POST /v1/books/{id}/{revision}/progress`. A new book starts at version zero. A write includes version, track and positionMs. The server serializes comparison and atomic replacement, checks track bounds and returns the current version with `accepted: false` on conflict. Retrying the same place is idempotent. Stale package revisions fail. Progress is stored in the private configuration directory by package revision. Protect this directory alongside registration state. No raw book package is modified.

Replacing a package changes its revision. The server starts a separate record. Existing local positions still use book ID, so use distinct IDs for different editions of a book.

## Saved passages

A 0.12 server started with `--sync-progress` advertises `passages: 1` on supported catalog entries. A paired client can read and update the edition at `GET` or `POST /v1/books/{id}/{revision}/passages`. **Every device paired to this library can read and edit its notes.** Bookmarks store a file and time. Highlights reference paragraph IDs and text offsets. The record includes any note you type. Selected ebook text is reconstructed from the edition on each device.

Each device writes locally first. It exchanges saved passages on open, after edits and every 30 seconds while the reader is open. Reopen the edition online to retry after offline use. A deletion marker prevents a stale device from bringing a removed passage back. Independently edited copies can both appear. Each edition has a 512 KiB limit and up to 8,000 records including deletion markers. Older hosts still support their existing features and keep new passages local.

### Search and saved colors in 0.13

Search uses the manifest already open in the reader. Neither the query nor search results are uploaded. While previewing a result, the reader continues to save the original resume position. Choosing **Keep here** commits the current audio location. Only the current reader session retains the return point.

The 0.12 server supports highlight colors without a migration. Non-default colors use three reserved final characters of the 43-character record ID. Older readers display the default color and can reset a color when editing a note. Synced notes remain visible to every device paired to the library.

## Optional Windows address override

For a paired HTTPS library with a known server address and a broken DNS route, a local `windows-route.json` beside `remote-library/state.json` can specify `serverId`, `origin` (the exact paired base URL) and `address` (an IP literal). Omit credentials. This file changes only the TCP destination for the matching saved library. DoBooks keeps the original hostname for TLS and HTTP and checks server identity. Remove the file and restart to use normal DNS again. Pairing, Android and other applications keep their usual routes.

DoBooks for Windows can host a personal, read-only LAN library of `.abook` files. DoBooks for Windows and Android and the separate AudioSubs Reader TV app can pair, browse, stream and keep offline copies. Android/TV remain player-only. No cloud account, discovery scan, router configuration, firewall modification or automatic server startup is provided.

## Windows GUI host

Build with `scripts/build_windows.ps1`, which targets **`lib/main_windows.dart`**. For development use `flutter run -d windows --target lib/main_windows.dart`; the generic `main.dart` entry point does not add hosting.

1. Open **Library tools → Host on this PC**. Select a source folder containing top-level `.abook` files; subfolders are not indexed. Source files are never changed.
2. Choose a public name, explicit bind IP and port (default `127.0.0.1:8765`; port `0` chooses an available port). Loopback is reachable only on this PC. For another device, explicitly bind the PC's LAN address or `0.0.0.0`, but give the client the PC's real LAN address, not `0.0.0.0`.
3. Either explicitly consent to trusted-LAN HTTP, or enable HTTPS and select a PEM certificate chain and private key. Press **Start server**.
4. Generate a pairing code privately and enter it on the intended client. Revoke paired clients from the host controls when required.
5. The host is app-scoped: leaving its settings to read/browse does not stop it. Use **Stop server** to stop sharing; closing the application ends the host. It is not an installed service or boot task.

HTTP is **unencrypted**: network observers can read books and bearer credentials. Use it only on a trusted private LAN, never public Wi-Fi or an Internet-exposed port. HTTPS uses normal certificate/hostname validation; there is no accept-any-certificate switch. A self-signed certificate is not trusted merely because it was selected on the server. Clients use a direct per-app transport that ignores OS proxy settings; global proxy settings are unchanged.

## Standalone pure-Dart host

The separate `server/` package shares the server implementation without importing Flutter platform packages or their unrelated native build hooks. Use Dart **3.13.2** and its committed lockfile (archive **4.5.2**, crypto **3.0.8**, path **1.9.1**).

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build_library_server.ps1
build/library_server/library_server.exe --help
build/library_server/library_server.exe --library C:/Books --config C:/Private/DoBooksHost --bind 192.168.1.10 --port 8765 --allow-lan-http --pair-file first-device.json
```

The address and folders above are examples; choose your own existing source and separate private configuration location. The build script accepts `-Dart C:/path/to/dart.exe` and `-SkipPubGet` (only with already-resolved pinned dependencies). It compiles `server/bin/library_server.dart` to `build/library_server/library_server.exe`; building does not start a listener. For source execution, from `server/` run `dart pub get --enforce-lockfile`, then `dart run bin/library_server.dart` with the same arguments.

| Argument | Meaning |
|---|---|
| `--library DIRECTORY` | Required source folder; top-level `.abook` only |
| `--config DIRECTORY` | Required private configuration location, separate from source |
| `--bind IP` | Explicit interface IP; default `127.0.0.1` |
| `--port PORT` | Default `8765`; `0` selects an available port |
| `--name NAME` | Public name, defaults to `DoBooks library` |
| `--allow-lan-http` | Explicit consent to plaintext trusted-LAN HTTP |
| `--tls-cert FILE`, `--tls-key FILE` | PEM chain and private key; supply together for HTTPS instead of plaintext |
| `--pair-file NAME.json` | Write a code into a **new** owner-only `CONFIG/private/NAME.json`, never stdout |
| `--revoke-clients` | Revoke all paired clients before accepting requests |
| `--help` | Show help without starting |

While running, owner stdin accepts `pair NAME.json`, `revoke`, `refresh`, and `stop`. Use a new filename for each pairing file. Read/share its code privately; files are deleted on expiry or shutdown. Ctrl+C also stops the server. `refresh` rebuilds the bounded catalog; `stop` cleans the owned session cache. Restart retains server identity and paired clients, but rebuilds snapshots.

Codes contain **six digits**, expire after **two minutes**, are **single-use**, and are invalidated after **five failed attempts**. At most **64 clients** may be paired; revoke old access when necessary. Server authentication persists as hashed credentials under owner-only Windows DACL protection. Client bearer credentials and host configuration are private app data. Never publish configuration, pairing files, tokens, TLS keys, signing material or private books. Credentials, codes and Authorization headers are not logged; the explicit owner display/private pairing file is not a diagnostic log.

## Pair, browse, listen and download

1. For the VPS, paste the complete invite into **Online library → Library invite** and press **Connect**. For the original connection form choose **Manual setup** and add a server using its bare origin, for example `http://192.168.1.10:8765` (no path, query, userinfo or fragment). Explicitly consent to HTTP if used. Enter the owner's fresh six-digit code and pair.
2. Check/refresh the server and browse books and covers. Catalogs are cached for offline browsing; cached metadata alone does not make audio available offline. Refresh after source changes; a changed source can invalidate an older revision rather than serving mixed content.
3. Open/stream a book without downloading the complete package. A complete existing local copy is preferred. Metadata opens the existing reader first; native playback receives bounded authenticated loopback asset URLs, not server credentials. Only the active book is exposed through the owned loopback bridge; it closes with the reader. Range/If-Range support enables seeking without whole-audio buffering.
4. Choose **Download** on the main shelf or **Book options → Download for offline use** in the connection manager. One transfer runs at a time, with progress and cancellation. Free app storage must cover **compressed package + expanded book + 64 MiB reserve**; actual free space is checked again at extraction. Length, ETag and SHA256 are verified while streaming, then safe ZIP extraction checks paths, bounds and CRC. A failed download cannot replace a good existing copy.
5. If the network drops, choose **Download** again. A server supporting byte ranges can resume the same package for up to seven days. The client verifies the range, length, revision and full SHA-256 before installing. A full response restarts the transfer. Explicit cancellation discards the partial file.
6. Remove a downloaded copy to free its local storage, or remove the server configuration to forget access. Removing a server **retains downloaded books and reading progress**. Removing only the copy also retains progress. Uninstall/clear-data still deletes private app data.

The device uses the stable manifest book ID for local and remote copies. Online progress is available as described above. Progress now lives in a global per-book-ID progress directory, independent of the local book folder. On access, old local `progress.json` is migrated and removed: **downgrading to an older app cannot see that migrated resume position**. Back up app data before a deliberate downgrade.

The existing reader's speed, whole-book jumps, following, fullscreen and first-Back-exits-fullscreen behavior remain. Failed/aborted media transfers surface errors, pause playback and clear stale highlighting; retry retains the reading position rather than silently pretending playback succeeded.

## Bounds and storage

## Server storage

On a 0.37.0 host with uploads enabled, open **Online library → Refresh** for the library cache size. Linux servers also show free space on the state volume. The 2 GiB reserve is part of that free space. The figures may lag by ten seconds. Upload checks use fresh measurements. Leave room for the incoming package, extracted files, reading index and the next encrypted backup.

The host validates the complete ZIP, including entry bounds, lengths and checksums. It reads stored audio and images directly by byte range. Seeking works even for the last few bytes of a track. Only assets named by the book are served. For ZIP-compressed entries the server expands the content once. Each book also retains its manifest and an optional reading index.

The service owns immutable, checksum-named uploads. Files supplied by an external program in the library directory keep a private snapshot so an edit cannot change the bytes of a stream in progress. Upgrading rebuilds the disposable cache automatically. Keep the source packages.

Shared cache storage is bounded at **128 GiB aggregate**, with **64 GiB per package** and **64 GiB expanded per book**, **100,000 entries/package**, **10,000 packages**, and **64 MiB per manifest** plus a **64 MiB shared budget for the compact catalog**. The catalog budget estimates retained titles, authors, asset names, durations, block lengths and entry overhead. Full text and word timings stay in the disk-backed manifest. If the catalog is full at upload verification, the server keeps the completed transfer under the normal resume rules. Free capacity and retry from the same paired client. These are rejection ceilings, not recommended device sizes or guaranteed free capacity. Keep room for source books and the separate cache. Covers are bounded to **8 MiB encoded**, with a **32 MiB / 128-entry** client cache. No arbitrary filesystem route is offered.

## Builds and local artifacts

DoBooks **0.7.0+7** uses Flutter **3.47.2 / Dart 3.13.2**. Preserve `pubspec.lock`: audioplayers **6.8.1** (Android **5.3.0**, Windows **4.4.1**), file_picker **12.3.0**, path_provider **2.1.6** (Android **2.3.1**), archive **4.5.2**, path **1.9.1**, crypto **3.0.8**, scrollable_positioned_list **0.3.8**. Windows needs Visual Studio C++ desktop tools; preparation packaging still uses its private Python3.12/LGPL runtime as described in README.

`scripts/build_android.ps1` builds the main ARM64/x86_64 player APK. Its development signing key is not a production/store identity; an in-place update requires the same application ID/key and a higher versionCode. A mismatched signer cannot update existing data in place. Local builds go in `dist/0.7.0/`. See the [upgrade guide](DOBOOKS_RENAME.md) for the Android installation options.

TV **1.1.0+2** deliberately keeps Flutter **3.32.8 / Dart 3.8.1**, API23 minimum, API35 compile/target and ARMv7; do not build it with the main Flutter SDK. Its README records the full pinned Java/Gradle/native dependencies and private stable signing/update procedure. TV artifacts belong in `dist/1.1.0/` in that checkout. Neither Android app contains the host or preparation runtime.

### DoBooks 0.8.0 local builds

The Windows ZIP contains the reader and preparation runtime. The standalone command-line server is `DoBooks-0.8.0-library-server-windows-x64.exe`. Pass the same `--config` directory as before to preserve your server identity and paired clients. Use `--name` to keep a custom name.

### Historical AudioSubs Reader 0.6.0 builds

The following sizes and hashes refer to the earlier 0.6.0 build. Its Windows bundle contained **1,369 files, 2,510,705,198 bytes**.

`dist/0.6.0/AudioSubsReader-0.6.0-windows-x64.SHA256SUMS.txt` hashes every bundle file (paths relative to `dist/0.6.0`). Its own identity is **245,441 bytes**, SHA256 `12df1aaddaf6ba5caf5b40689e4df5b8356c0eb78fb6b4b935075f809311e245`. A directory has no single file SHA256; this manifest identifies its complete contents. For reference, the player executable is **140,800 bytes**, SHA256 `fa9ef898d324c1fcbac09361977ecae63356e63fc8f13b78e6951f2eaf153809`; compiled Flutter `data/app.so` is **8,078,216 bytes**, SHA256 `355e122288f408dc58e172054af9ed4078d4ed468f4744869ddf2c402d5e3847`.

| File under `dist/0.6.0/` | Bytes | SHA256 |
|---|---:|---|
| `AudioSubsReader-0.6.0-library-server-windows-x64.exe` | 7,333,888 | `2d918822084724e44d761fbde5eb23562f3b2cf2ed59db3ab77d78253f40b307` |
| `AudioSubsReader-0.6.0-ffmpeg-lgpl-source.zip` | 16,504,067 | `d7da0712e4f7144dc541e59c86df26a3496dc4f9d035610afe00c71447a5577b` |
| `AudioSubsReader-0.6.0-android-arm64-x86_64.apk` | 40,934,141 | `3098891fb3f62caaeb0574ac935343fdbdc527e22b8f973009659a8bdc1f08ec` |

The named server EXE is standalone: use it in place of `build/library_server/library_server.exe` in the operating commands above; it does not require the Windows player bundle. `SHA256SUMS.txt` records these files and the bundle checksum manifest. The source ZIP includes FFmpeg/PyAV source, provenance, local changes, configuration and `REBUILD.txt`; retain it alongside any copied Windows bundle and follow that rebuilding workflow. Retain component notices and replaceable shared FFmpeg libraries. The recorded upstream release URL is not evidence of publication; these are local artifacts only. Collected notices do not grant an application licence or resolve publisher review obligations.

Package inspection established main APK minimum **API24**, complete **ARM64/x86_64** Flutter payloads and **development/debug signer, v2 only**. An extra ARMv7 `libdartjni` is not a complete ARMv7 Flutter build. The TV checkout's `dist/1.1.0/AudioSubsReaderTV-1.1.0-android6-armeabi-v7a.apk` is **17,391,711 bytes**, SHA256 `72c3c164f7840b6a80f0f9844df7a3071ffbdf8fe6b0ce0fd5a082ab3f380c26`, with complete **API23/ARMv7** payload and the private stable signer, **v1/v2**. Package inspection alone does not establish runtime network behavior.

## Historical verification for 0.6.0

Source checks reported **115 main tests passed, plus one Windows symlink-privilege skip**, **107 TV tests passed**, and clean analyzers. These are automated checks, not physical-device proof.

The actual standalone server returned exact bytes for closed/open/suffix HTTP ranges with **206** and a **778,444-byte HEAD length**. Changed source returned **409**. Real self-signed HTTPS was rejected by default; explicitly trusting the fixture CA through normal validation succeeded. This does not establish that every client/device trusts a private CA.

An actual Windows release paired, browsed a cover and streamed before a local copy existed. A per-process WASAPI meter sampled nonzero PCM peaks up to **0.8404**, without recording audio; the displayed clock advanced **0:03 → 0:06** with changing phrase highlights. ±15-second jumps crossed both tracks; at **2×**, native playback automatically advanced track1 → track2 at whole-book **0:27**. The owner confirmed hearing the PC sample.

Windows also opened the chapter list and sought to chapter 1. Manual wheel scrolling cleared the current cue and exposed **Resume following**; activating it restored following. F11 entered actual **3440×1440** text-only fullscreen and Escape returned to the reader. Existing global appearance was preserved. A native download completed validation and displayed its local-copy badge; after the actual server stopped, the downloaded copy opened and played at **0:03**, **2×**, with highlighting.

After restarting the final Windows process, the paired server, **4,428 ms** resume position, **2×**, and existing appearance returned. Both downloaded WAV files and the artwork matched their source archive SHA256s.

The final native Windows **Host library on this PC** screen started a separate loopback host serving the selected public fixture. Its real `/v1/info` returned **200**, remained reachable after navigating away, and was stopped explicitly through the host screen; closing the owned player exited normally. No firewall rule was added.

The main release also ran on an owned **API35/x86_64 emulator**: pairing, artwork, streaming before download, changing highlights (**0:03 → 0:07**), cross-track jumps, chapters, **2×** automatic advancement, validated download and restart persistence were observed. AudioFlinger identified the app's active **16 kHz mono PCM16** track and non-standby output; this is digital-output evidence, not physical handset-speaker confirmation. With the actual server stopped, cached browsing remained available, connection checking reported an error, and downloaded media played **0:15 → 0:20** at **2×** with changing highlights.

A bounded fixture proxy exercised native Android errors: **401** required pairing again; a **188,653 / 754,614-byte** truncated transfer installed no copy; synthetic **60 GiB package + 60 GiB expanded** metadata triggered insufficient-space handling before any package request, without filling the disk. Fresh retry downloaded without appending or a Range header. The first interruption diagnostic incorrectly blamed storage; the source-stream error boundary and cleanup handling were repaired, with the typed network-error regression failing before and passing after. Final full suites passed without the isolated Windows test's shutdown socket-handle warning; that warning was not suppressed.

The repaired final Android APK was installed in place and the native truncated-transfer scenario repeated: the UI correctly reported a network interruption, offered no local copy, and Retry completed validation from a fresh GET. With emulator networking disabled, process restart retained **0:20, 2×, Phrase**; local playback advanced **0:22 → 0:25** across the track boundary with highlighting. Emulator networking was then restored.

The final TV APK completed real D-pad-only URL/keypad pairing, artwork browsing, streaming, owner-confirmed audible synchronized narration, seeking/2× automatic track advancement, chapter selection, fullscreen/Back, bounded-transfer cancellation, validated download, local-copy removal, disconnected offline playback and process restart. The owner confirmed retained paused progress/rate and explicit Play after standby/wake. Detailed measurements and proof limits are in the TV checkout's `VERIFICATION.md`. The TV test used a temporary ADB reverse tunnel, not a direct Windows LAN-port/firewall test; all owned test transports/server were stopped. No credentials, private books, configurations or screenshots are included here.

## Shared listening time and goals

A 0.17 server with `--sync-progress` advertises `listening: 1` in the authenticated catalog. A paired client sends `POST /v1/listening` with a random installation ID, matched catalog IDs and revisions, and cumulative milliseconds per local day. It never sends recordings, passage text or session start times through this endpoint. The server retains the greatest reported count per installation, revision and date. Each response contains totals from the other installations. Clients cache those totals separately so a retry cannot count a peer's time twice.

The optional goal is in minutes per day. Zero disables it. Goal edits include the last observed version. A stale editor gets the current value back. All paired devices on this personal server can see combined time for shared books and change the goal. Each client keeps using its existing reading position and local playback speed.

## Device handoff in 0.18

The versioned progress endpoint accepts an optional device category (`PC`, `Tablet` or `Phone`). A successful position update records the server time as `savedAt` in milliseconds since the Unix epoch. Only the category is sent to identify the type of device. The timestamp helps order shelf entries. Decisions about a position use the server version and the last acknowledged position, so a rewind or a device with an inaccurate clock cannot be mistaken for older progress.

An open, paused foreground reader checks for a newer position every 15 seconds, on return and before restarting after a gap. It preserves local speed. Active playback, temporary previews, loops, pending writes and divergent local positions prevent automatic movement. If the two devices changed positions independently, the next open keeps the existing choice of positions. No new pairing, library migration or public endpoint is needed.

## Up Next and reading status in 0.19

With `--sync-progress`, the authenticated catalog advertises `planVersion` for each available edition. Paired clients read and update `/v1/books/{id}/{revision}/plan` with GET and POST. Queue rank, status, star rating and up to 1,000 finish dates share a version separate from the audio position. A repeated identical write succeeds. A stale version with different content returns the current record and `accepted: false`. The server stores these records under `plan-<revision>.json` in its private directory.

Local edits survive a restart. Clients combine compatible offline edits and ask the reader to choose when changes disagree. While a book is playing the shelf can refresh the queue without moving playback. Clients connected to a server without this feature keep local edits until support is available. Queue order follows matching editions on the same server. Autoplay and automatic download preferences stay on each device.

## Ebook positions in 0.21

A library running 0.21.0 with `--sync-progress` advertises `textPlaces: 1` on each authenticated catalog entry. Clients send the optional `textPlace` in the edition's existing reading plan. Its zero-based block number and UTF-16 offset identify the text. The chapter index and whole percentage are hints for the shelf. The server checks the location against the indexed edition. This record contains no passage text. No change to the audiobook position endpoint is required.

The reader loads the latest available plan when opening a matching book. It saves text changes locally, batches writes to the server and retries pending edits on sync. Opening the book loads its newer place. Starting with 0.22, an active reader can also accept a new place without reopening the book. Edits to unrelated fields such as a rating can merge. If both devices changed the text position, open **Review changes** on the shelf and choose the version to keep.

An older client can still edit the queue or rating on a 0.21 server. Omitting the text position keeps the stored one. A 0.21 client retains text positions locally when connected to a server without this capability.

## Reading activity in 0.22

The authenticated catalog advertises `activity: 1` when progress sync is enabled. A compatible client opts in on the existing `/v1/listening` request. For each matched edition and calendar day it sends four cumulative values in order — quiet reading milliseconds, milliseconds following the narration, sampled words and the corresponding sampled reading milliseconds. The service enforces bounds, rejects overlap greater than playback and merges each device counter by maximum. A reply contains the other devices’ contributions. Clients never re-upload those cached totals.

Reading and combined goals have independent versions. The existing listening goal and history retain their original format. The first saved library handles goal sync. A stale goal edit returns the newer server setting. A client with an older library still records activity locally. The existing encrypted backup includes the extra counters and goals in `listening-v1.json`.

Plan responses now include the server save time and an optional PC, Tablet or Phone label when an ebook position changes. Rating and queue edits preserve the previous label and timestamp. Open readers offer newer positions without seeking the recording. The activity counters carry no book passages, search terms or page-by-page history.

## Notebook in 0.23

Notebook uses the existing edition-specific passages endpoint. No new VPS permissions or installation steps are needed on a 0.22 server. Dated entries preserve the 43-character record ID envelope, with a format marker, creation time, random identity and a type or ink suffix. Ebook bookmarks store a short text range anchored at the selected block and UTF-16 offset. Their placeholder audio fields are ignored. A pre-0.23 reader can render the range as a highlight. Editing that entry on an older reader can remove its bookmark metadata.

Discover fetches validated book manifests through the paired library without starting a player. Local search includes original ebook text and never sends the search query to the server. Cached manifests contain text and timings. The client separates them by pairing, book and revision, removes older cached entries over 128 MiB and clears that pairing's entries on disconnect. Streaming a cached match still checks server identity and authorization. Use Offline library to keep media on this device.

Portable backups include this device's own daily activity counters and anonymous journal ID. Restore before pairing on a fresh replacement, or merge back into the same installation. Continue to use normal server sync when setting up a second active device.

## Reading indexes and offline ebooks in 0.24

When a catalog entry advertises `indexVersion: 1`, `indexBytes` and `indexHash`, the paired device can fetch `/v1/books/{id}/{revision}/reading-index`. The index uses gzip and signed deltas for the six timing fields. Clients verify the advertised size and SHA-256 digest, bound decompression and validate every decoded offset and timing. Book identity and progress still use the original revision and manifest digest. The legacy endpoint remains available. Only paired devices can fetch an index.

While the app is open, the shelf prepares missing compact indexes after refreshing the catalog. An ebook-only download includes illustrations as well as text and timings. It is committed as a separate directory after the last file has arrived. An interrupted request retries on a later eligible refresh. Full downloads keep their existing resume and verification workflow.

Ebooks are scoped to the server pairing and edition. They are excluded from automatic search-cache eviction and removed with their pairing. Removing an eligible full download can retain the ebook without downloading it again. Playback opens a local media bridge. The first stream from an offline ebook checks the paired server identity and requests the original edition’s audio over the existing authorized asset route.

Pin and favourite markers live in the existing passage identifier format. The server continues treating these as opaque identifiers. Toggling either flag uses the normal edit and deletion merge rules and preserves the creation time for dated entries.

## Standalone books in 0.25

The authenticated reader sends `X-DoBooks-Standalone: 1` on the catalog request. Preserve this header at the reverse proxy. Without it the server lists only paired books for compatibility. Standalone packages use the same bounded ZIP container with an explicit `format` of `ebook` or `audiobook` in book.json and the catalog. Omitted format still means a paired book. Ebook locations travel through reading plans and saved passages. Audio-only books use recording positions and audio bookmarks. The reading index includes the edition format.

Raw media and EPUB files are imported by the reader. The VPS continues to take only prepared .abook packages. Upgrade the server before uploading standalone titles. On Windows or Android use **Details → Upload to …** for a local standalone edition. If uploads are disabled or the connection is offline, refresh after enabling uploads and reconnecting. A new pairing of previously independent sources is a separate edition.
