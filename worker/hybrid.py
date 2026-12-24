"""Conservative gap filling between unchanged Precision cues."""
from collections import Counter
from itertools import pairwise

from alignment import tokenize


def key(cue):
    return cue['track'], cue['blockId'], cue['start'], cue['end']


def _between(left, right, fast, counts, lookup, ordinal):
    # Require adjacent Precision anchors, an intact ordered run of Fast
    # matches, and every intervening lexical token exactly once.
    a, b = key(left), key(right)
    if a[:2] != b[:2] or a[3] >= b[2]:
        return []
    room = right['startMs'] - left['endMs']
    if room < 60 or room > 2200 or counts[a] != 1 or counts[b] != 1:
        return []
    first, last = lookup.get(a), lookup.get(b)
    if first is None or last is None or not 2 <= last-first <= 5:
        return []
    run = fast[first:last+1]
    previous = None
    for cue in run:
        span = key(cue)
        number = ordinal.get(span[1:])
        if (span[:2] != a[:2] or span not in lookup or number is None
                or (previous is not None and previous+1 != number)):
            return []
        previous = number
    begin = left['startMs'] - run[0]['startMs']
    finish = right['startMs'] - run[-1]['startMs']
    if max(abs(begin), abs(finish)) > 160 or abs(finish-begin) > 160:
        return []
    if abs(left['endMs'] - run[0]['endMs']) > 200:
        return []
    # Interpolate small local offsets rather than extrapolating across a
    # chapter. Apply the same transform to any shared cue boundary.
    duration = run[-1]['startMs'] - run[0]['startMs']
    if duration <= 0 or duration > 3500:
        return []

    def adjust(t):
        return t + begin + round((finish-begin)*(t-run[0]['startMs'])/duration)

    result = []
    previous_end = left['endMs']
    for cue in run[1:-1]:
        if counts[key(cue)] or not 60 <= cue['endMs']-cue['startMs'] <= 850:
            return []
        start, end = adjust(cue['startMs']), adjust(cue['endMs'])
        lo = max(start, previous_end)
        hi = min(end, right['startMs'])
        if lo-start > 80 or end-hi > 80 or not 60 <= hi-lo <= 900:
            return []
        result.append(dict(cue, startMs=lo, endMs=hi))
        previous_end = hi
    return result


def fill_gaps(blocks, precision, fast):
    """Return a new list. Original cue dictionaries are never rewritten."""
    if not precision or not fast:
        return list(precision)
    ordinal = {}
    for block in blocks:
        text = ''.join(run['text'] for run in block['runs'])
        for i, (_, start, end) in enumerate(tokenize(text)):
            ordinal[block['id'], start, end] = i
    counts = Counter(map(key, precision))
    fast_counts = Counter(map(key, fast))
    lookup = {key(c): i for i, c in enumerate(fast) if fast_counts[key(c)] == 1}
    combined = [precision[0]]
    for left, right in pairwise(precision):
        if left['blockId'] == right['blockId'] and right['startMs'] - left['endMs'] >= 60:
            combined.extend(_between(left, right, fast, counts, lookup, ordinal))
        combined.append(right)
    return combined
