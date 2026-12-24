# DoBooks 0.7.1 · build 8

Local Windows and Android builds, a standalone Windows server and an Ubuntu x86_64 installation archive are in `dist/0.7.1`. No publication or server deployment is part of this build.

## Reading on more than one device

1. Prepare an .abook on Windows. Upload it once to your [Ubuntu library](deploy/ubuntu/README.md) or use **Library tools → Host on this PC** for occasional LAN access.
2. Enter one fresh invite per device under **Online library → Library invite**. An invite looks like `books.example.com 123456` and uses HTTPS. **Manual setup** retains explicit LAN settings.
3. A single saved library opens directly and refreshes in the background. Tap a book to open it. A local copy takes priority. **Book options** includes offline download and removal.

The server distributes books. Reading positions and appearance stay on each device. This release has no automatic cross-device position sync. The separate TV project did not receive these UI changes.

## Backup and transfer

* **Library tools → Back up reading data** saves DoBooks-reading.json with positions by stable book ID and reader preferences. It excludes books, server connections, tokens and model files.
* On Windows, **Export books and reading data** creates a new folder with a JSON backup and one portable .abook per local book. Stream-only books need an offline copy before export. Check available disk space first.
* To move devices, open the matching .abook files and use **Restore reading data** with the saved JSON. Confirming replaces matching positions and appearance. Back up the destination first. Positions for absent books are kept for later. Use the same edition and ID. Connect the new device separately.
* Keep a copy outside app storage. Uninstalling a variant or clearing app data removes that variant's private storage.

## Android signing

Preview and standard have separate application IDs. Both local builds use the existing development key. The standard 0.7.0 build and this 0.7.1 standard APK share a certificate. The archived 0.6.0 standard APK has a different certificate. Preserve that installation until the original key is available or the books and positions have been transferred safely. The separate Preview variant is the safer trial path.

Before distribution, keep a stable signing key and protected backup outside the project. A new key changes the update path for installed users. Standard release builds read `android/key.properties` when present. Use `storeFile` with an absolute path using forward slashes, plus `storePassword`, `keyAlias` and `keyPassword`. Keep that file local and private. Preview uses the development signer. Pass the actual prior APK to `-UpdateFrom` to check ID, signing certificate and increasing build number before copying the result to dist.

## Rebuild and test

Follow the [Windows prerequisites](README.md) first. Use a fresh output directory or move existing artifacts before publishing another build of the same version. The portable ZIP omits personal books and speech models. Keep its matching FFmpeg source ZIP with it. The local unpacked DoBooks folder also has the models available on this PC.

```powershell
$python = 'worker/.venv/Scripts/python.exe'
.\scripts\build_windows.ps1 -Cuda
& $python scripts/package_windows.py
& $python scripts/package_windows.py --verify-only
.\scripts\build_android.ps1 -Preview -UpdateFrom dist/0.7.0/DoBooks-Preview-0.7.0-android-arm64-x86_64.apk
.\scripts\build_android.ps1 -UpdateFrom dist/0.7.0/DoBooks-0.7.0-android-arm64-x86_64.apk
.\scripts\build_library_server.ps1
& $python scripts/build_vps.py
dart analyze lib test tool server/bin
flutter test --no-pub
& $python -m unittest discover -s worker/tests
```

The Windows build can reuse an existing packaged worker with `-SkipWorker`. Use Python 3.11+ and a Dart SDK with Linux x64 compilation support. The Linux archive builder accepts `--sdk` for a nonstandard SDK path. The standalone Windows executable is built under `build/library_server`. Copy that executable to dist under the versioned name when assembling the local bundle.

To run the optional HTTPS smoke test, set the following variables. It uses a disposable localhost certificate trusted only by the test process. It starts and stops a local server with synthetic package data.

```powershell
$env:DOBOOKS_SERVER = "$PWD/build/library_server/library_server.exe"
$env:PYTHON = "$PWD/worker/.venv/Scripts/python.exe"
$env:OPENSSL = 'C:/Program Files/Git/usr/bin/openssl.exe'
flutter test --no-pub tool/vps_smoke_test.dart
```

## Verification scope

* The Windows build reused the existing worker runtime and refreshed the dependency notices. The app opened with the existing storage identity. The portable archive was checked against all 1,442 release files and the matching source archive.
* Static analysis was clean. The Flutter suite passed 132 tests and skipped one Windows symlink case. All 44 Python tests passed. The additional HTTPS smoke test covered invite issuance and reuse rejection, persisted pairing across restart, ranged media access, a package download and offline opening.
* Preview updated in place on a Samsung SM-X200 tablet. Manual loopback pairing over USB, browsing a sample catalog and reopening the saved library worked. The temporary connection was removed. The regular Android app and phone were left alone.
* The Ubuntu archive passed file format, permissions, content and installer syntax checks. The Linux service and Caddy configuration still need verification on the intended Ubuntu host.
* Physical Bluetooth routing, interruptions, extended background playback and battery impact remain unverified. The [benchmark](BENCHMARK.md) covers one distinct book so far. Keep the current engine defaults pending listening labels and a broader sample.
