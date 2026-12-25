# Comparing Fast and Precision

Use Python 3.11 or newer. You need a pair of prepared .abook files from the same source. The first is Precision and the second is Fast. The caller supplies the engine labels because older Precision packages have no engine field. Keep test books and reports outside version control. Do not include private books in a release.

## Run a comparison

```powershell
$python = 'worker/.venv/Scripts/python.exe'
& $python scripts/alignment_benchmark.py --pair novelA path/to/precision.abook path/to/fast.abook --samples 48 --seed 71 --out build/bench/run1
```

Repeat `--pair` on the same command for each additional title or edition, using a distinct short ID. Each title gets a separate result. Pick a fresh output directory for every run. The script refuses to replace an existing review sheet.

* **report.html** shows the start-time gap per book and track. Open it locally.
* **report.json** records the source fingerprint, durations, counts, signed bias, absolute gaps, large differences and any label scores. It has no prose or audio from the source.
* **review.csv** contains an unfilled timing sheet. It has no engine predictions. Keep a copy with your filled labels.

## What is measured

The script streams the ordered audio assets through SHA-256 and compares the digests, durations and all text blocks. It validates cue times, order, UTF-16 boundaries, track indexes and IDs. A comparison only includes unique matches on the tuple of track index, block ID, start and end text offsets. Tracks and offsets are zero-based. Repeated spans with multiple possible timings are counted separately. Missing spans are reported by engine.

A positive signed difference means Fast starts later. Absolute gaps use the median, nearest-rank 95th percentile and a count strictly above 500 ms. **Agreement cannot establish accuracy.** Both engines can make the same mistake. Recognition coverage and mapped audio are different measurements. Use neither as a substitute for a listening check.

## Add listening labels

1. For each sample, locate the block and UTF-16 range in book.json. The text is the concatenation of the block's runs. Listen to the matching source track near `seek_ms`. This is a rough lead-in. For large disagreements, listen to a wider window.
2. Enter the first audible onset of that word in `human_start_ms` as integer milliseconds from the start of that track. Use an audio editor with a waveform when possible. Leave uncertain or missing words blank. Review without seeing the engines' timings.
3. Keep the six identifying fields and the group intact. The sample group uses a seeded draw in each equal-count interval of the shared spans in narration order. The outlier group covers up to 20 large discrepancies, excluding sampled spans. Report their errors separately.
4. Save as UTF-8 CSV. Rerun with the same source pair and a new output folder.

```powershell
& $python scripts/alignment_benchmark.py --pair novelA path/to/precision.abook path/to/fast.abook --samples 48 --seed 71 --labels build/bench/run1/review.csv --out build/bench/scored
```

Human-reference errors use each engine's predicted onset minus the supplied time. Duplicate, unrelated, ambiguous and out-of-track labels fail validation. The report shows the number of usable labels. Scores apply to the reviewed shared spans. Check omissions separately.

Before changing defaults, compare several independent titles including dialogue, long silences, multiple narrators and chapter changes. Reuse labels for subsequent engine builds only with the same audio and text fingerprint. Measure preparation runtime separately on the same hardware.

## Hybrid recovery test

Use the original Precision and Fast packages from the same edition. The script runs the Hybrid merge itself. It accepts older Precision exports with no engine label and expects the second input to carry Fast metadata. No model or GPU is needed.

```powershell
& $python scripts/hybrid_benchmark.py path/to/precision.abook path/to/fast.abook --gaps 200 --seed 80 --out build/bench/hybrid
& $python scripts/hybrid_benchmark.py path/to/precision.abook path/to/fast.abook --gaps 200 --seed 80 --labels build/bench/hybrid/review.csv --out build/bench/hybrid-scored
```

The first pass hides up to 200 disjoint spans of each length from one to four Precision cues. It chooses them before consulting Fast, keeps an anchor on each side and stays inside each track and block. See `report.html` for complete gaps, recovered words and median and 95th percentile absolute start offsets. Only recovered cues contribute to those timing differences. They measure agreement with the hidden Precision cues. Real gaps can have different causes.

A second pass uses all available Precision cues. It checks that no original cue changed and rejects overlaps or duplicate new spans. The review sheet samples up to 60 **new** timings. It contains no text. The seek hint is rounded to whole seconds. Older sheets used an exact two-second lead-in, so use the offline player for blind review. Locate the word as described above and enter the audible onset in `human_start_ms`, enter `absent` for an omission or substitution, `variant` for a related spoken form such as “toward” read as “towards”, or leave uncertain rows empty. Save a copy. The second command scores it with the same inputs. Unspoken words are counted separately from the timing statistics.

Check that book and narration cover the same chapters. With partial recordings, prepare both packages from an EPUB whose reading order covers just the recorded chapters. The matcher can reject a chapter excerpt paired with a full novel.

### Listen without seeing predictions

The offline review tool uses PyAV from the preparation worker. Supply one blank review sheet and a package with exactly the same ordered audio, text blocks and durations. For a multi-book comparison, split the sheet by book first. Use a new file for each independent reviewer.

```powershell
& $python scripts/listening_review.py path/to/precision.abook build/bench/hybrid/review.csv --out build/bench/listen.html --seed 92
```

Open the generated HTML locally. It randomizes the review order and the position of each word within a five-second window. Only clip-relative times are shown. Listen to the whole clip and then place the marker on the waveform. Use **From marker** and **Around marker** to check it. Adjust in 10 ms steps or with the slider. Mark the first audible onset of the highlighted word, choose **Word absent** for a clear substitution or omission, **Word variant** for a different form, or **Unsure** for an ambiguous boundary. The ordinary shared-span comparison only accepts onset labels or blanks. Export the CSV before closing. It converts marks to track-relative milliseconds and preserves the span identifiers. Legacy Hybrid seek hints are rounded before export. Browser storage is optional.

**Keep this page private.** Unlike the numeric reports, it contains short clips from the book and the surrounding text. It runs without a server. The clips can be heard by anyone with the file. Do not commit or distribute generated review pages.

Use the exported CSV with `--labels`. For a separate machine-assisted review, a sheet with a `model_start_ms` column instead of `human_start_ms` can be passed with `--model-labels`. It is scored separately. The scorer validates every row, including blanks, and rejects mixed reviewer columns. Blank entries remain uncertain or unmarked. Variants and omissions are reported separately and excluded from onset errors. A label recorded with model assistance should never be treated as an independent human measurement.

### Two readings of the same story

An exploratory model-assisted listening check used the story chapter from [Project Gutenberg’s The Gift of the Magi](https://www.gutenberg.org/ebooks/7256). The recordings were the LibriVox readings by [Betsie Bush](https://librivox.org/the-gift-of-the-magi-by-o-henry/) and [Patti Brugman, track 10](https://librivox.org/christmas-short-works-collection-2007/). Both used identical ebook blocks, English small.en with CUDA float16, English acoustic timing and the Fast matcher. The benchmark used seed 80 and 200 requested gaps per size.

One assistant reviewed all new word estimates in five-second windows with shuffled order and randomized lead-ins (seed 641). Only the target, context and clip were available to the listener. Estimates were recorded before comparison with Hybrid. The check used split playback and spectrograms. No independent human ratings were collected.

| Recording | New estimates | Timed | Absent or substituted | Median absolute error | P95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bush | 13 | 11 | 2 | 52 ms | 189 ms |
| Brugman | 11 | 3 | 8 | 44 ms | 95 ms |

The smaller P95 in the second reading covers just three timed words. Eight other additions had no matching spoken word in the review. The two readings have different gaps, so this comparison cannot isolate a narrator effect. For future builds, check whether the algorithm can reject unspoken words while keeping useful onsets on a fresh recording. Keep Precision as the default pending further evaluation.

### Check playback indexing after preparation

The optional Flutter smoke test imports a finished Hybrid package into a disposable library. It reopens the book, checks local track files, and verifies highlight lookup at the start and last millisecond of every cue. Ensure the temporary directory has space for the unpacked book.

```powershell
$env:DOBOOKS_HYBRID_PACKAGE = 'D:\Books\sample (Hybrid).abook'
flutter test tool/hybrid_smoke_test.dart
```
