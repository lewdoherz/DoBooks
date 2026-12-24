# DoBooks Fast matcher

The Windows worker uses the acoustic model and matching code from [Libri revision 9dd059d](https://github.com/Sadsnake1/libri/tree/9dd059d0c4107cdc0424890bbd54ba9b8a85765d). The source copy under `libri/` includes the MIT notice. The Android client uses AndroidX Media3 independently and contains no preparation code.

## Build

Use JDK 21 x64 with `java`, `javac`, `jar` and `jlink` available, plus the project's Python environment. The build reuses matching Gradle artifacts or downloads them from Maven Central, verifying SHA-256 against `scripts/kotlin-deps.txt`. Run these commands from the repository root.

```powershell
# Optional build-only compiler for the faster native matching loop
worker\.venv\Scripts\python.exe -m pip install --no-deps --target worker/build/compilers ziglang==0.13.0
.\scripts\build_fast.ps1 -BundleJava
```

Alternatively, put Zig on PATH or pass `-Zig` with a path to zig.exe. The optional Windows x64 DLL uses SSE4.1. If the CPU lacks that support, the DLL is absent or the native self-check fails, the worker uses the slower portable Kotlin code. The packaged Windows build invokes the Fast build automatically and includes a java.base runtime. A development build without `-BundleJava` can use Java 17+ on PATH. No runtime network access is required for Fast.

Run `worker\.venv\Scripts\python.exe worker\prepare.py --request request.json` with a request such as

```json
{
  "engine": "fast",
  "language": "auto",
  "ebook": "C:/Books/Example.epub",
  "audio": ["C:/Books/01.mp3", "C:/Books/02.mp3"],
  "output": "C:/Books/Example (Fast).abook"
}
```

## What ships

- The upstream Kotlin sources come from `core/src/main/kotlin/libri/core/sync` and its `beads` subdirectory. The model is `core/src/main/resources/libri/core/sync/hearing.bin`. The optional accelerated rows come from `app/src/main/kotlin/libri/app/audio/FastRows.kt` and `app/src/main/cpp/bead_rows.c`.
- DoBooks supplies `Align.kt` and `../fast_alignment.py`. PyAV streams 16 kHz mono samples over a private pipe, aligned to each track's measured duration. The JVM retains overlapping windows and model scores. It searches the full book and returns trusted time ranges and UTF-16 positions. The Python boundary removes surrounding punctuation, splits cues at file boundaries and writes the existing schema. Neither process needs a transcript or a temporary copy of the decoded audio.
- The worker rejects a weak match below Libri's 30% full-search threshold. A mapped interval can still contain a wrong word. Speech patterns are less distinctive in repeated text, slow dialogue and long pauses. Model time resolution is 40 ms for the final path.
- Keep `NOTICE.txt`, the [Libri licence](libri/LICENSE), Kotlin's Apache licence and the Java runtime legal directory with the build. The DoBooks 0.8.0 Windows release uses Eclipse Temurin 21.0.13.1+2, with only java.base linked. The matching source is provided as OpenJDK21U-jdk-sources_21.0.13.1_2.tar.gz alongside the Windows package. See [upstream sources and metadata](https://github.com/adoptium/temurin21-binaries/releases/tag/jdk-21.0.13.1%2B2). To reproduce this runtime, use that Windows x64 JDK with the jlink invocation in scripts/build_fast.ps1. Future builds must check the version and include their corresponding sources.

## Verification on one English book

The native Windows run processed 36,952.258 seconds of audio across 16 MP3 files in 139.8 seconds including packaging. It produced 89,393 Fast cues, with 99.77% of audio mapped. The source worker and standalone executable produced identical manifests apart from the generated book ID. The 16 audio hashes and all 3,314 ebook blocks were identical to the pre-existing Precision package.

The comparison joined cues on track, block ID and both text offsets. Of 85,554 comparable Precision cues, the median absolute difference in word start was 40 ms. The 95th percentile was 385 ms, and 2,745 differed by over 500 ms. These figures measure agreement on a single book. No human word boundary labels were used.

On a tablet-sized Android 15 emulator, both versions imported, sought to 4:40:51 and advanced to the same next sentence. The local track positions after that step differed by 40 ms. Selection playback, background track advance, media commands while asleep and restoring progress were exercised. The emulator had audio output disabled. Speaker quality and physical Bluetooth hardware were not assessed.
