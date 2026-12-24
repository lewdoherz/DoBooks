"""Refine recognizer times against pauses in the same decoded audio chunk."""
from bisect import bisect_left
from statistics import median


def frame_levels(samples):
    """10 ms RMS levels in dBFS for the worker's mono 16 kHz float samples."""
    import numpy as np

    frames = samples[:len(samples) // 160 * 160].reshape(-1, 160)
    return 10 * np.log10(np.mean(frames * frames, axis=1) + 1e-12)


def _pauses(levels, offset_ms):
    """Find sustained quiet followed by a clear onset. Ignore brief clicks."""
    import numpy as np

    if len(levels) < 24:
        return
    loud = np.percentile(levels, 90)
    if loud < -65:
        return
    threshold = max(-75, loud - 36)
    active = np.convolve((levels > threshold).astype(int), [1] * 5, mode="same") >= 3
    edges = np.diff(np.r_[1, active, 0])
    for left, right in zip(np.flatnonzero(edges == -1), np.flatnonzero(edges == 1)):
        if right - left < 20 or np.count_nonzero(levels[right:right + 12] > loud - 24) < 4:
            continue
        yield offset_ms + int(left) * 10, offset_ms + int(right) * 10


def refine_times(words: list[dict], levels, offset_ms: int, stop_ms: int, *, compensate=True):
    """Adjust existing track-local timestamps in place, never adding or reordering words."""
    if not words:
        return
    starts = [word["startMs"] for word in words]
    pauses = list(_pauses(levels, offset_ms))
    leads = []
    for quiet, onset in pauses:
        index = bisect_left(starts, quiet - 80)
        if not 0 < index < len(words):
            continue
        end, start = words[index - 1]["endMs"], starts[index]
        # Require an actual recognizer gap close to both measured boundaries.
        if start - end >= 180 and abs(quiet - end) <= 450 and -120 <= onset - start <= 850:
            leads.append(min(quiet - end, onset - start))

    # Trailing consonants and breaths can outlast a word. Only compensate a
    # consistent early bias, using half the median and staying inside the chunk.
    delay = 0
    if compensate and len(leads) >= 5 and sum(lead >= 80 for lead in leads) >= 0.75 * len(leads):
        room = stop_ms - max(word["endMs"] for word in words)
        delay = max(0, min(120, round(median(leads) / 2), room))
        for word in words:
            word["startMs"] += delay
            word["endMs"] += delay

    for quiet, onset in pauses:
        # Only trim a word that actually reaches the onset. Never jump an
        # intervening word, consume the next cue or create a flashing sliver.
        index = bisect_left(starts, quiet - delay)
        if index == len(words):
            continue
        word = words[index]
        start, end = word["startMs"], word["endMs"]
        limit = end
        if index + 1 < len(words):
            limit = min(limit, words[index + 1]["startMs"])
        if not (120 <= onset - start <= 1200 and onset - 60 <= limit <= onset + 1200):
            continue
        word["startMs"] = max(start, min(onset - 30, limit - 80))
