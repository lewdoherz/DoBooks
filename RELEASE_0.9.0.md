# DoBooks 0.9.0 preview

**Precision is still the default.** Use this preview if you want to test Hybrid timing on a separate copy of a book. The stable download remains [DoBooks 0.8.0](https://github.com/lewdoherz/DoBooks/releases/tag/v0.8.0).

## Try Hybrid

1. On Windows, extract the entire ZIP to a new folder and start `DoBooks/audiosubs_reader.exe`. The Windows build is unsigned. Review the bundled dependency terms. The first use of a speech model requires a download unless it is already installed.
2. Choose your DRM-free EPUB and the corresponding audio tracks in narration order. Select **Hybrid**. It runs Precision followed by Fast, so allow extra time. Transcription progress now accounts for the length of each track.
3. Open the **(Hybrid)** file. Check **Alignment details** for the number of estimates, and compare passages with the original book. The output has its own book ID. Existing copies and reading positions remain available. Sync uses the same package on each device.

The extra pass fills up to four consecutive words in a short gap when both surrounding timings agree closely. The words must be in one paragraph on the same track. Original cues stay fixed. If the extra matcher cannot run or rejects the edition, the worker saves the Precision timings and explains the fallback. The extra cues can still be wrong, particularly around pauses, skipped words and dialogue.

## Compatibility

- The app keeps the previous Windows profile and Android IDs. Back up your library before trying a preview. Android **Preview** has a separate library from the standard app. Both APKs use a development signing key. If an update reports a different signer, keep your installed app and its data.
- The book format and server API are unchanged. A working 0.8.0 personal library can stay online. Android reads these books and shows Hybrid details. Book preparation runs on Windows.
- The release includes SHA-256 checksums, the corresponding FFmpeg/PyAV and OpenJDK sources and the Fast matcher attribution. Models and personal library files stay outside the archives.

## What the benchmark measures

The [local benchmark](BENCHMARK.md#hybrid-recovery-test) now produces a gap recovery report and a blind review sheet for newly added words. Seed 80 on a two-chapter sample from [Project Gutenberg](https://www.gutenberg.org/ebooks/11) and [LibriVox](https://librivox.org/200) gave the following results. Both engines used the same first two chapters of *Alice’s Adventures in Wonderland* with matching EPUB reading order. Precision used small.en and English acoustic timing on CPU with int8 compute.

| Missing words per gap | Hidden cues recovered | Median difference | 95th percentile |
| --- | ---: | ---: | ---: |
| 1 | 112 / 200 | 21.5 ms | 98 ms |
| 2 | 200 / 400 | 31.5 ms | 153 ms |
| 3 | 261 / 600 | 33 ms | 124 ms |
| 4 | 232 / 564 | 38 ms | 160 ms |

With no timings hidden, the merge retained all 4,221 Precision cues and added 18 estimates. These measurements compare against Precision on one small sample. They cannot establish listening accuracy. The review sheet lets listeners record independent word onsets or flag words the narrator omitted. More labeled listening tests are needed before considering a change to the default.
