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
