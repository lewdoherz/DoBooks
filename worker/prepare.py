"""Independent EPUB + timed speech -> portable .abook preparation worker."""
from __future__ import annotations

import argparse
from bisect import bisect_left
import json
import math
import os
from pathlib import Path
import sys
import tempfile
import uuid
import zipfile

from alignment import align
from checkpoints import Checkpoints
from fast_alignment import align_fast
from hybrid import fill_gaps
from epub import read_epub
from linked_book import load_linked, linked_track
from cuda_runtime import configure_windows_cuda
from timing import frame_levels, refine_times
from mp3_seek import write_audio
import acoustic


class PreparationError(ValueError):
    pass


def emit(kind: str, **values):
    print(json.dumps({"type": kind, **values}, ensure_ascii=False), flush=True)


def progress(message: str, value: float | None = None):
    fields = {"message": message}
    if value is not None:
        fields["progress"] = min(1.0, max(0.0, value))
    emit("progress", **fields)


def required_path(value, label: str) -> Path:
    if not isinstance(value, str) or not value.strip():
        raise PreparationError(f"{label} must be a nonempty path")
    return Path(value).expanduser().resolve()


def audio_duration(path: Path) -> int:
    # PyAV is also faster-whisper's decoder; no system ffmpeg installation is required.
    import av
    with av.open(str(path)) as container:
        streams = list(container.streams.audio)
        if not streams:
            raise PreparationError(f"No audio stream in {path.name}")
        stream = streams[0]
        seconds = None
        if stream.duration is not None and stream.time_base is not None:
            seconds = float(stream.duration * stream.time_base)
        elif container.duration is not None:
            seconds = container.duration / av.time_base
        if seconds is None or not math.isfinite(seconds) or seconds <= 0:
            # Some WAV/streaming containers have no useful duration metadata.
            seconds = 0.0
            for frame in container.decode(stream):
                duration = frame.samples / frame.sample_rate
                if frame.time is not None:
                    seconds = max(seconds, float(frame.time) + duration)
                else:
                    seconds += duration
        milliseconds = round(seconds * 1000)
        if milliseconds <= 0:
            raise PreparationError(f"Audio track is empty or has invalid duration: {path.name}")
        return milliseconds


def normalize_words(words, duration_ms: int, label: str) -> list[dict]:
    if not isinstance(words, list):
        raise PreparationError(f"{label} must be a list of word objects")
    result = []
    previous_start = -1
    for index, word in enumerate(words):
        if not isinstance(word, dict) or not isinstance(word.get("word"), str):
            raise PreparationError(f"Invalid word object in {label}, word {index + 1}")
        start, end = word.get("start"), word.get("end")
        if (isinstance(start, bool) or isinstance(end, bool)
                or not isinstance(start, (int, float)) or not isinstance(end, (int, float))
                or not math.isfinite(start) or not math.isfinite(end)
                or start < 0 or end <= start):
            raise PreparationError(f"Invalid word timestamps in {label}, word {index + 1}")
        start_ms, end_ms = round(start * 1000), round(end * 1000)
        if start_ms < previous_start or end_ms > duration_ms:
            raise PreparationError(f"Unordered or out-of-track word timestamps in {label}, word {index + 1}")
        previous_start = start_ms
        if end_ms > start_ms:
            result.append({"word": word["word"], "startMs": start_ms, "endMs": end_ms})
    return result


def ordered_predictions(words: list[dict]) -> list[dict]:
    """Keep a longest strictly increasing sequence of generated word starts.

    Whisper can backtrack between clips, or emit a single early jump ahead.
    Do not sort spoken text, invent times, or let one outlier discard a whole
    phrase. Equal millisecond starts would collapse a cue during refinement.
    External transcript input goes straight to strict normalize_words instead.
    """
    starts, tails, parents = [], [], []
    for i, word in enumerate(words):
        start = round(word["start"] * 1000)
        if start >= round(word["end"] * 1000):
            continue
        slot = bisect_left(starts, start)
        if slot < len(starts) and starts[slot] == start:
            continue
        parents.append((i, tails[slot - 1] if slot else -1))
        if slot == len(starts):
            starts.append(start)
            tails.append(len(parents) - 1)
        else:
            starts[slot], tails[slot] = start, len(parents) - 1
    if len(tails) == len(words):
        return words
    result = []
    index = tails[-1] if tails else -1
    while index >= 0:
        i, index = parents[index]
        result.append(words[i])
    result.reverse()
    return result


def audio_chunks(path: Path, seconds: int = 90):
    """Yield bounded mono 16 kHz float32 chunks and sample-exact absolute offsets.

    The yielded buffer is reused on the next iteration; consume it synchronously.
    Flush the resampler so a partial final frame is never lost.
    """
    import av
    import numpy as np
    rate = 16000
    capacity = rate * seconds
    if capacity <= 0:
        raise PreparationError("Audio chunk duration must be positive")
    buffer = np.empty(capacity, dtype=np.float32)
    filled = 0
    emitted = 0
    with av.open(str(path)) as container:
        if not container.streams.audio:
            raise PreparationError(f"No audio stream in {path.name}")
        stream = container.streams.audio[0]
        resampler = av.AudioResampler(format="s16", layout="mono", rate=rate)

        def frames():
            for frame in container.decode(stream):
                yield from resampler.resample(frame)
            yield from resampler.resample(None)

        for frame in frames():
            samples = frame.to_ndarray().reshape(-1)
            position = 0
            while position < len(samples):
                count = min(capacity - filled, len(samples) - position)
                np.multiply(samples[position:position + count], 1.0 / 32768.0,
                            out=buffer[filled:filled + count], casting="unsafe")
                position += count
                filled += count
                if filled == capacity:
                    yield emitted / rate, buffer
                    emitted += filled
                    filled = 0
        if filled:
            yield emitted / rate, buffer[:filled]


def chapter_chunks(path: Path, start_ms: int, end_ms: int, seconds: int):
    """Clip on the same 16 kHz sample clock as full preparation.

    Stream past the prefix rather than trusting approximate container seeks.
    Return offsets relative to the cut. Never pass adjacent audio to ASR.
    """
    low, high = start_ms * 16, end_ms * 16
    # Keep the first inference window full even when a cut lands close to
    # a decoder chunk boundary.
    import numpy as np
    buf = np.empty(min(seconds * 16000, high - low), dtype=np.float32)
    count = written = 0
    for offset, samples in audio_chunks(path, seconds=10):
        base = round(offset * 16000)
        left, right = max(0, low - base), min(len(samples), high - base)
        while left < right:
            take = min(right - left, len(buf) - count)
            buf[count:count + take] = samples[left:left + take]
            left += take
            count += take
            if count == len(buf):
                yield written / 16000, buf
                written += count
                count = 0
        if base + len(samples) >= high:
            break
    if count:
        yield written / 16000, buf[:count]


def transcribe(paths: list[Path], durations: list[int], request: dict,
               secondary: list[list[dict]] | None = None,
               recovery: list[Checkpoints] | None = None) -> list[list[dict]]:
    transcript = request.get("transcript")
    if transcript:
        path = required_path(transcript, "transcript")
        data = json.loads(path.read_text(encoding="utf-8-sig"))
        if not isinstance(data, list) or len(data) != len(paths):
            raise PreparationError("transcript must contain one word list per audio track, in track order")
        progress("Reading supplied word timestamps", 0.2)
        return [normalize_words(words, duration, f"transcript track {index + 1}")
                for index, (words, duration) in enumerate(zip(data, durations))]
    model = request.get("model")
    if not isinstance(model, str) or not model.strip():
        raise PreparationError("model must be a downloaded model directory or a cached faster-whisper model ID")
    device = request.get("device", "cpu")
    compute_type = request.get("computeType", "int8")
    language = request.get("language", "auto")
    if device not in ("cpu", "cuda"):
        raise PreparationError("device must be cpu or cuda")
    if compute_type not in ("int8", "float16", "float32"):
        raise PreparationError("computeType must be int8, float16, or float32")
    if not isinstance(language, str) or not language:
        raise PreparationError("language must be auto or an ISO language code")
    if device == "cuda":
        progress("Loading CUDA 12 / cuDNN 9 runtime", 0.14)
        configure_windows_cuda()
    # Never allow inference to download a model implicitly.
    progress("Loading local transcription model", 0.15)
    from faster_whisper import WhisperModel
    engine = WhisperModel(model, device=device, compute_type=compute_type, local_files_only=True)
    # English timing is an explicit, local companion to a downloaded speech
    # model. Never fetch weights from an inference path or use English letter
    # predictions to time other languages.
    companion = Path(model).resolve().parent / acoustic.MODEL / "model.onnx"
    if request.get("englishTimingModel"):
        companion = required_path(request["englishTimingModel"], "English timing model")
        if not companion.is_file():
            raise PreparationError("English timing model missing. Restore or download the complete model pair.")
    timing_available = companion.is_file() and language in ("auto", "en")
    if timing_available:
        from faster_whisper import BatchedInferencePipeline
        batched = BatchedInferencePipeline(model=engine)
        timing = None
    cache = None
    if recovery is not None:
        cache = Checkpoints.open(request, companion if timing_available else None, len(paths))
        if cache is not None:
            recovery.append(cache)
    transcripts = []
    total_ms = sum(durations)
    elapsed_ms = 0
    for track, path in enumerate(paths):
        # Intro tracks can be a few seconds beside hour-long chapters.
        # Weight progress by the recorded duration, including silent chunks.
        def position(ms=0):
            return 0.2 + 0.6 * (elapsed_ms + min(durations[track], max(0, ms))) / total_ms

        key = cache.key(path, durations[track]) if cache else None
        saved = Checkpoints.read(key, durations[track])
        if saved is not None:
            words, acoustic_track = saved
            transcripts.append(words)
            if secondary is not None and timing_available:
                secondary.append(acoustic_track)
            progress(f"Restored track {track + 1}/{len(paths)}: {path.name}", position(durations[track]))
            elapsed_ms += durations[track]
            continue
        progress(f"Transcribing track {track + 1}/{len(paths)}: {path.name}", position())
        words = []
        acoustic_track = []
        known_english = timing_available and (language == "en" or not engine.model.is_multilingual)
        seconds = 180 if known_english else 90
        if request.get("action") == "chapter":
            start, end = request["ranges"][track]
            chunks = chapter_chunks(path, start, end, seconds)
        else:
            chunks = audio_chunks(path, seconds=seconds)
        for offset, samples in chunks:
            chunk_words = []
            precise = known_english
            if timing_available and not known_english:
                detected, confidence, _ = engine.detect_language(audio=samples[:30 * 16000])
                precise = detected == "en" and confidence >= 0.8
            if precise:
                if timing is None:
                    progress("Loading English acoustic word timing", position())
                    timing = acoustic.load_model(companion, device)
                clips = acoustic.speech_clips(samples)
                if not clips:
                    progress(f"Transcribing track {track + 1}/{len(paths)}",
                             position(1000 * (offset + len(samples) / 16000)))
                    continue
                segments, _ = batched.transcribe(
                    samples, language="en", word_timestamps=True, beam_size=3,
                    batch_size=8 if device == "cuda" else 1,
                    clip_timestamps=clips, vad_filter=False)
            else:
                segments, _ = engine.transcribe(samples, language=None if language == "auto" else language,
                                               task="transcribe", word_timestamps=True, vad_filter=True, beam_size=5)
            chunk_duration = len(samples) / 16000
            for segment in segments:
                for word in segment.words or []:
                    # Ignore zero-duration/padded hallucinations, never assign their
                    # timestamps to real text or interpolate across chunk boundaries.
                    start, end = offset + word.start, offset + word.end
                    if (0 <= word.start < word.end <= chunk_duration
                            and round(end * 1000) <= durations[track]):
                        chunk_words.append({"word": word.word, "start": start, "end": end})
                progress(f"Transcribing track {track + 1}/{len(paths)}",
                         position(1000 * (offset + min(segment.end, chunk_duration))))
            ordered = ordered_predictions(chunk_words)
            omitted = len(chunk_words) - len(ordered)
            if omitted:
                progress(f"Track {track + 1} at {int(offset)} s · skipped {omitted} conflicting word timing(s)",
                         position(1000 * (offset + chunk_duration)))
            timed = normalize_words(ordered, durations[track], f"transcription track {track + 1}")
            stop_ms = min(durations[track], round((offset + chunk_duration) * 1000))
            offset_ms = round(offset * 1000)
            if precise:
                labels = acoustic.emissions(timing, samples)
                acoustic.refine_english(timed, labels, samples, offset_ms, stop_ms)
                acoustic_track.extend(acoustic.secondary_words(labels, offset_ms, stop_ms))
            elif timed:
                refine_times(timed, frame_levels(samples), offset_ms, stop_ms)
            words.extend(timed)
        if cache and not cache.write(key, words, acoustic_track):
            progress(f"Could not save recovery data for track {track + 1}", position(durations[track]))
        transcripts.append(words)
        elapsed_ms += durations[track]
        if secondary is not None and timing_available:
            secondary.append(acoustic_track)
    return transcripts


def align_transcripts(blocks, transcripts, secondary):
    cues, summary = align(blocks, transcripts)
    if any(secondary):
        alternatives, _ = align(blocks, secondary)
        combined = acoustic.recover(cues, alternatives, blocks)
        added = len(combined) - len(cues)
        summary["additionalAcousticMatches"] = added
        summary["matchedWords"] += added
        summary["recognizedWords"] += added
        summary["coverage"] = len(combined) / max(1, summary["recognizedWords"])
        cues = combined
    return cues, summary


def publish_archive(output: Path, book: dict, audio: list[Path], images: dict[str, bytes]) -> int:
    manifest = json.dumps(book, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(manifest) > 64 * 1024 * 1024:
        raise PreparationError("Book manifest exceeds the reader's 64 MiB safety limit")
    if sum(path.stat().st_size for path in audio) + sum(map(len, images.values())) + len(manifest) > 64 * 1024 ** 3 - 1024 ** 2:
        raise PreparationError("Book package exceeds the reader's 64 GiB safety limit")
    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(prefix=".abook-", suffix=".tmp", dir=output.parent)
    os.close(descriptor)
    temporary = Path(temporary_name)
    adjusted = 0
    try:
        with zipfile.ZipFile(temporary, "w", allowZip64=True) as archive:
            archive.writestr("book.json", manifest, compress_type=zipfile.ZIP_DEFLATED)
            for track, source in zip(book["tracks"], audio):
                adjusted += int(write_audio(archive, source, track["path"]))
            for name, data in images.items():
                archive.writestr(name, data, compress_type=zipfile.ZIP_STORED)
        # Flush before publishing. A concurrent creator must never be overwritten.
        with temporary.open("rb+") as stream:
            os.fsync(stream.fileno())
        if os.name == "nt":
            os.rename(temporary, output)  # Windows rename fails when destination exists.
        else:
            os.link(temporary, output)  # Atomic create-if-absent on POSIX.
            temporary.unlink()
    finally:
        temporary.unlink(missing_ok=True)
    return adjusted


def reprocess_chapter(request: dict):
    """Return relative cue offsets only. The client validates and merges them."""
    if request.get("engine") != "precision" or request.get("transcript"):
        raise PreparationError("Chapter processing requires local Precision inference")
    output = required_path(request.get("output"), "output")
    audio, ranges, blocks = (request.get(name) for name in ("audio", "ranges", "blocks"))
    if (output.suffix != ".json" or output.exists()
            or not all(isinstance(v, list) and v for v in (audio, ranges, blocks))
            or len(audio) != len(ranges)):
        raise PreparationError("Expected chapter text and one range per recording")
    paths = [required_path(p, "recording") for p in audio]
    durations = []
    for path, span in zip(paths, ranges):
        if (not isinstance(span, list) or len(span) != 2
                or not all(type(t) is int for t in span)
                or not 0 <= span[0] < span[1] <= audio_duration(path) + 1000):
            raise PreparationError("Invalid chapter range")
        durations.append(span[1] - span[0])
    secondary = []
    transcripts = transcribe(paths, durations, request, secondary)
    progress("Matching the selected chapter", 0.9)
    cues, summary = align_transcripts(blocks, transcripts, secondary)
    if not cues:
        raise PreparationError("No matches in this chapter. Previous timings kept.")
    with output.open("x", encoding="utf-8") as result:
        json.dump({"cues": cues, "summary": summary}, result, separators=(",", ":"))
    emit("done", output=str(output))


def prepare(request_path: Path):
    request = json.loads(request_path.read_text(encoding="utf-8-sig"))
    if not isinstance(request, dict):
        raise PreparationError("request must be a JSON object")
    if request.get("action") == "chapter":
        return reprocess_chapter(request)
    ebook_path = required_path(request.get("ebook"), "ebook")
    output = required_path(request.get("output"), "output")
    if output.suffix.lower() != ".abook":
        raise PreparationError("output must have the .abook extension")
    if output.exists():
        raise PreparationError("Output already exists; choose a new .abook filename")
    raw_audio = request.get("audio")
    if not isinstance(raw_audio, list) or not raw_audio:
        raise PreparationError("audio must be a nonempty ordered list of paths")
    audio = [required_path(path, "audio entry") for path in raw_audio]
    for path in [ebook_path, *audio]:
        if not path.is_file():
            raise PreparationError(f"Input file does not exist: {path}")
    engine = request.get("engine", "precision")
    if engine not in ("precision", "fast", "hybrid"):
        raise PreparationError("Unknown preparation engine")
    if engine == "fast" and request.get("transcript"):
        raise PreparationError("Use Precision with supplied transcript timing")
    sources = []
    if "linked" in request:
        progress("Checking linked editions and illustrations", 0.02)
        ebook, sources = load_linked(ebook_path, audio, request["linked"])
    else:
        progress("Reading EPUB spine and semantic formatting", 0.02)
        ebook = read_epub(ebook_path)
    durations = []
    for index, path in enumerate(audio):
        progress(f"Reading audio duration {index + 1}/{len(audio)}", 0.05 + 0.08 * index / len(audio))
        durations.append(audio_duration(path))
    secondary = []
    recovery = []
    if engine == "fast":
        cues, alignment = align_fast(ebook, audio, durations, request.get("language") or "auto", progress)
    else:
        transcripts = transcribe(audio, durations, request, secondary, recovery)
        progress("Aligning unique ebook anchors and timed words", 0.82)
        cues, alignment = align_transcripts(ebook.blocks, transcripts, secondary)
    if engine == "hybrid":
        # Keep Precision diagnostics separate. Recovered cues are estimates,
        # not additional recognized words.
        alignment.update(engine="hybrid", hybridAdded=0)
        try:
            def hybrid_progress(message, value=None):
                progress(message, 0.83 + 0.08 * max(0, min(1, value or 0)))
            supplemental, details = align_fast(
                ebook, audio, durations, request.get("language") or "auto", hybrid_progress)
            merged = fill_gaps(ebook.blocks, cues, supplemental)
            alignment["hybridAdded"] = len(merged) - len(cues)
            alignment["hybridMappedAudioFraction"] = details["mappedAudioFraction"]
            cues = merged
            progress(f"Hybrid recovered {alignment['hybridAdded']} additional word cues", 0.91)
        except (ValueError, OSError) as error:
            warning = f"Fast pass unavailable. Kept Precision cues. {error}"
            alignment["warnings"].append(warning)
            progress(warning, 0.91)
    alignment["warnings"] = ebook.warnings + alignment["warnings"]
    if engine in ("precision", "hybrid") and not request.get("transcript"):
        alignment["warnings"].append("Boundary words or out-of-range recognizer timestamps may be omitted.")
    tracks = []
    for index, (path, duration) in enumerate(zip(audio, durations)):
        extension = path.suffix.lower()
        if not extension or not extension[1:].isascii() or not extension[1:].isalnum() or len(extension) > 12:
            raise PreparationError(f"Audio filename needs a simple extension: {path.name}")
        labels = linked_track(sources[index], duration) if sources else {"title": path.stem}
        tracks.append({"path": f"audio/{index:03d}{extension}", **labels, "durationMs": duration})
    book = {"schemaVersion": 1, "id": str(uuid.uuid4()), "title": ebook.title, "author": ebook.author,
            "blocks": ebook.blocks, "tracks": tracks, "cues": cues, "alignment": alignment}
    progress("Packaging portable book and original audio", 0.92)
    adjusted = publish_archive(output, book, audio, ebook.images)
    for cache in recovery:
        cache.finish()
    emit("done", output=str(output), engine=engine, mappedAudioFraction=alignment.get("mappedAudioFraction"),
         hybridAdded=alignment.get("hybridAdded"),
         matchedWords=alignment["matchedWords"], recognizedWords=alignment.get("recognizedWords"),
         englishTiming=any(secondary), mp3SeekTablesRemoved=adjusted)


def download_model(model: str, root: Path, with_english_timing: bool = False):
    if not model or "\\" in model or any(part in ("", ".", "..") for part in model.split("/")):
        raise PreparationError("MODEL must be a faster-whisper model alias or repository ID")
    name = model.split("/")[-1]
    if any(character not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-" for character in name):
        raise PreparationError("MODEL contains unsafe directory characters")
    target = root.resolve() / name
    progress(f"Downloading transcription model {model}; this explicitly requires network access", 0.0)
    from faster_whisper.utils import download_model as fetch_model
    result = fetch_model(model, output_dir=str(target), local_files_only=False)
    if with_english_timing:
        progress("Downloading English acoustic timing model", 0.65)
        from huggingface_hub import hf_hub_download
        directory = root.resolve() / acoustic.MODEL
        downloaded = Path(hf_hub_download(f"Xenova/{acoustic.MODEL}", "onnx/model.onnx",
                                         revision=acoustic.REVISION, local_dir=str(directory)))
        acoustic.verify_model(downloaded)
        os.replace(downloaded, directory / "model.onnx")
    emit("done", output=str(Path(result).resolve()), model=model)


def main() -> int:
    # Flutter reads stdout as UTF-8 JSONL even on legacy Windows code pages.
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="strict")
    parser = argparse.ArgumentParser(description=__doc__)
    def argument_error(message):
        raise PreparationError(message)
    parser.error = argument_error
    command = parser.add_mutually_exclusive_group(required=True)
    command.add_argument("--request", type=Path, help="Preparation request JSON file")
    command.add_argument("--download-model", metavar="MODEL", help="Explicitly download a faster-whisper model")
    parser.add_argument("--model-directory", type=Path, help="Model cache root; MODEL subdirectory is created")
    parser.add_argument("--with-english-timing", action="store_true", help="Also download the English timing model")
    try:
        args = parser.parse_args()
        if args.download_model:
            if args.model_directory is None:
                raise PreparationError("--download-model requires --model-directory")
            download_model(args.download_model, args.model_directory, args.with_english_timing)
        else:
            if args.model_directory is not None or args.with_english_timing:
                raise PreparationError("Model download options require --download-model")
            prepare(args.request)
        return 0
    except KeyboardInterrupt:
        emit("error", message="Preparation cancelled")
        return 130
    except Exception as error:
        emit("error", message=f"{type(error).__name__}: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
