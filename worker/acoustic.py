"""Optional English word timing from independent Wav2Vec2 CTC emissions."""
from __future__ import annotations

import hashlib
from pathlib import Path

import numpy as np

from alignment import match_tokens, tokenize
from timing import frame_levels, refine_times

MODEL = "wav2vec2-base-960h"
REVISION = "a19f851b3d42865797e410752b4c570c871e4825"
DIGEST = "e46614273f03ff4b87923a965e417fa72004825522cb007c9c25633b8475490d"
# The pinned English model uses 20 ms frames, with blank at 0 and separator at 4.
VOCAB = "****|etaonihsrdlumwcfgypbvk'xjqz"


def verify_model(path: Path):
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != DIGEST:
            raise ValueError(f"Unexpected English timing model. Download {MODEL} again.")


def load_model(path: Path, device: str):
    import onnxruntime as ort

    verify_model(path)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 4
    providers = ["CPUExecutionProvider"]
    if device == "cuda" and "CUDAExecutionProvider" in ort.get_available_providers():
        providers.insert(0, ("CUDAExecutionProvider", {"cudnn_conv_algo_search": "HEURISTIC",
                                                     "arena_extend_strategy": "kSameAsRequested"}))
    return ort.InferenceSession(str(path), sess_options=options, providers=providers)


def speech_clips(samples):
    """Split near quiet spots without deleting silence or changing the time base."""
    frames = samples[:len(samples) // 160 * 160].reshape(-1, 160)
    if not len(frames):
        return []
    cuts = [0]
    if len(frames) > 2950:
        energy = np.mean(frames ** 2, axis=1)
        quiet = np.convolve((energy < 1e-5).astype(np.float32), np.ones(40), mode="same")
        while len(frames) - cuts[-1] > 2950:
            lo, hi = cuts[-1] + 2100, cuts[-1] + 2850
            # Prefer about 26 s of audio, with room for a pause on either side.
            score = quiet[lo:hi] - 0.002 * abs(np.arange(lo, hi) - cuts[-1] - 2600)
            cuts.append(lo + int(np.argmax(score)))
    cuts.append(len(frames))
    return [{"start": a / 100, "end": b / 100} for a, b in zip(cuts, cuts[1:])]


def emissions(session, samples):
    """Retain 18 s centers, providing 1 s of context on both sides where possible."""
    outputs = []
    for mid in range(0, len(samples) - 399, 18 * 16000):
        left = max(0, mid - 16000)
        x = samples[left:mid + 19 * 16000]
        normalized = (x - x.mean()) / np.sqrt(x.var() + 1e-7)
        scores = session.run(None, {"input_values": normalized[None].astype(np.float32)})[0][0]
        offset = (mid - left) // 320
        outputs.append(scores[offset:offset + 900].argmax(axis=1))
    return np.concatenate(outputs) if outputs else np.empty(0, dtype=int)


def acoustic_words(labels, offset_ms):
    """Collapse adjacent duplicate CTC labels. Track first and last letter peaks."""
    word = ""
    for j in np.flatnonzero(labels):
        if j and labels[j] == labels[j - 1]:
            continue
        label = VOCAB[labels[j]]
        if label in "*|":
            if word:
                yield word, start, end
            word = ""
        else:
            if not word:
                start = offset_ms + int(j) * 20
            word += label
            end = offset_ms + int(j) * 20 + 20
    if word:
        yield word, start, end


def refine_english(words, labels, samples, offset_ms, stop_ms):
    """Use measured character peaks only for corresponding, nearby words."""
    if not words:
        return 0
    evidence = list(acoustic_words(labels, offset_ms))
    tokens = [(token, i) for i, word in enumerate(words) for token, _, _ in tokenize(word["word"])]
    mapping = match_tokens([t for t, _ in tokens], [w for w, _, _ in evidence])
    refine_times(words, frame_levels(samples), offset_ms, stop_ms, compensate=False)
    matched = 0
    for j, k in mapping.items():
        _, i = tokens[j]
        if ((j and tokens[j - 1][1] == i) or (j + 1 < len(tokens) and tokens[j + 1][1] == i)):
            continue  # Keep multi-token recognizer words intact.
        _, first, last = evidence[k]
        word = words[i]
        if (abs(first - word["startMs"]) > 1200 or abs(last - word["endMs"]) > 1200):
            continue
        # CTC peaks are inside phonemes. Include the acoustic margins around
        # the first and last peaks, bounded by the chunk and adjacent words.
        start = max(offset_ms, first - 50)
        end = min(stop_ms, last + 40)
        if i and start <= words[i - 1]["startMs"]:
            continue
        if i + 1 < len(words) and start >= words[i + 1]["startMs"] - 20:
            continue
        word.update(startMs=start, endMs=end)
        matched += 1
    for left, right in zip(words, words[1:]):
        if left["endMs"] > right["startMs"]:
            left["endMs"] = right["startMs"]
    return matched


def secondary_words(labels, offset_ms, stop_ms):
    """Another recognition stream for passages Whisper may have skipped."""
    for word, start, end in acoustic_words(labels, offset_ms):
        yield {"word": word, "startMs": max(offset_ms, start - 50), "endMs": min(stop_ms, end + 40)}


def recover(cues, secondary, blocks):
    """Accept extra acoustic matches only between text and time anchors in the same track."""
    index = {block["id"]: i for i, block in enumerate(blocks)}
    def location(cue):
        return index[cue["blockId"]], cue["start"]
    result = []
    cursor = 0
    for cue in secondary:
        while cursor < len(cues) and location(cues[cursor]) < location(cue):
            result.append(cues[cursor])
            cursor += 1
        if not result or cursor == len(cues):
            continue
        left, right = result[-1], cues[cursor]
        if (left["track"] != cue["track"] or right["track"] != cue["track"]
                or (index[left["blockId"]], left["end"]) > location(cue)
                or (index[cue["blockId"]], cue["end"]) > location(right)):
            continue
        start = max(left["endMs"], cue["startMs"])
        end = min(right["startMs"], cue["endMs"])
        if end - start >= 60 and start - cue["startMs"] <= 80 and cue["endMs"] - end <= 80:
            result.append(dict(cue, startMs=start, endMs=end))
    return result + cues[cursor:]
