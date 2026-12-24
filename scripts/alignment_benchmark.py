"""Compare matched cue starts for identical sources. No model, network or extraction."""
import argparse
from collections import Counter
import csv
import hashlib
import html
import json
import math
from pathlib import Path
from random import Random
import re
import statistics
import zipfile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def identity(obj):
    data = json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(',', ':'))
    return hashlib.sha256(data.encode()).hexdigest()


def read(path):
    with zipfile.ZipFile(path) as package:
        names = package.namelist()
        require(names.count('book.json') == 1, 'Expected one book.json')
        book = json.loads(package.read('book.json'))
        require(book['schemaVersion'] == 1, 'Unsupported package schema')
        tracks = book['tracks']
        require(tracks, 'Missing audio')
        media = []
        for track in tracks:
            name, duration = track['path'], track['durationMs']
            require(names.count(name) == 1 and type(duration) is int and duration > 0, 'Invalid track')
            with package.open(name) as stream:
                media.append((duration, hashlib.file_digest(stream, 'sha256').hexdigest()))
    blocks = book['blocks']
    texts = {b['id']: ''.join(run['text'] for run in b['runs']).encode('utf-16-le') for b in blocks}
    require(len(texts) == len(blocks), 'Duplicate block ID')
    require(all(isinstance(b, str) and re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.:-]*', b)
                for b in texts), 'Block ID cannot be exported safely to CSV')
    starts, repeated = {}, set()
    last = (-1, 0)
    for cue in book['cues']:
        track, block, lo, hi, start, end = (cue[k] for k in
                ('track', 'blockId', 'start', 'end', 'startMs', 'endMs'))
        require(all(type(i) is int for i in (track, lo, hi, start, end)), 'Non-integer cue')
        require(0 <= track < len(media) and 0 <= start < end <= media[track][0], 'Invalid time range')
        require(last <= (track, start), 'Cues overlap or are out of order')
        last = (track, end)
        require(block in texts and 0 <= lo < hi <= len(texts[block]) // 2, 'Invalid UTF-16 range')
        texts[block][lo*2:hi*2].decode('utf-16-le')  # Also reject split surrogate pairs.
        key = (track, block, lo, hi)
        if key in starts:
            repeated.add(key)
        starts[key] = start
    return (identity([blocks, media]), [t[0] for t in media], starts, repeated, len(book['cues']))


def metrics(deltas):
    values = sorted(map(abs, deltas))
    if not values:
        return {'count': 0, 'median_abs_ms': None, 'p95_abs_ms': None,
                'median_signed_ms': None, 'over_500_ms': 0}
    return {'count': len(values), 'median_abs_ms': statistics.median(values),
            'p95_abs_ms': values[math.ceil(.95 * len(values)) - 1],
            'median_signed_ms': statistics.median(deltas),
            'over_500_ms': sum(d > 500 for d in values)}


def compare(label, precision, fast, samples=48, seed=71):
    require(re.fullmatch('[A-Za-z0-9][A-Za-z0-9_.-]{0,79}', label), 'Use a short case ID')
    source, durations, p, pd, pn = read(precision)
    other, _, f, fd, fn = read(fast)
    require(source == other, f'{label}: text blocks, ordered audio or durations differ')
    both = p.keys() & f.keys()
    shared = sorted(both - pd - fd, key=lambda k: (k[0], p[k]))
    grouped = [[] for _ in durations]
    for key in shared:
        grouped[key[0]].append(f[key] - p[key])
    report = dict(case=label, source_sha256=source, duration_ms=sum(durations),
                  precision_cues=pn, fast_cues=fn, precision_unique_spans=len(p),
                  fast_unique_spans=len(f), precision_repeated_spans=len(pd),
                  fast_repeated_spans=len(fd), precision_only=len(p.keys() - f.keys()),
                  fast_only=len(f.keys() - p.keys()), ambiguous_common=len(both) - len(shared),
                  agreement=metrics([f[k] - p[k] for k in shared]),
                  tracks=[dict(track=i, **metrics(d)) for i, d in enumerate(grouped)])
    # One independent draw per equal-size stratum in narration order.
    rng = Random(seed)
    n = min(samples, len(shared))
    random_keys = [shared[rng.randrange(i*len(shared)//n, (i+1)*len(shared)//n)] for i in range(n)]
    worst = sorted(shared, key=lambda k: abs(f[k] - p[k]), reverse=True)[:min(20, n)]
    rows = []
    for group, keys in [('sample', random_keys), ('outlier', worst)]:
        for key in keys:
            track, block, lo, hi = key
            if group == 'outlier' and key in random_keys:
                continue
            rows.append(dict(case=label, source_sha256=source, group=group, track=track,
                             block_id=block, start_utf16=lo, end_utf16=hi,
                             seek_ms=max(0, (p[key]+f[key])//2-2000), human_start_ms=''))
    data = (source, durations, p, pd, f, fd)
    return report, rows, data


def score(data, labels):
    source, durations, p, pd, f, fd = data
    result = {}
    seen = set()
    for row in labels:
        require(row['source_sha256'] == source, 'Review sheet is for a different source')
        if not row['human_start_ms'].strip():
            continue
        key = int(row['track']), row['block_id'], int(row['start_utf16']), int(row['end_utf16'])
        require(key in p and key in f and key not in pd and key not in fd, 'Unmatched human label')
        require(key not in seen, 'Duplicate human label')
        seen.add(key)
        t = int(row['human_start_ms'])
        require(0 <= t < durations[key[0]], 'Label outside audio')
        group = row['group']
        require(group in ('sample', 'outlier'), 'Unknown label group')
        errors = result.setdefault(group, {'precision': [], 'fast': []})
        errors['precision'].append(p[key] - t)
        errors['fast'].append(f[key] - t)
    return {g: {engine: metrics(e) for engine, e in errors.items()} for g, errors in result.items()}


def render(reports):
    parts = ['''<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>DoBooks • Timing report</title><style>
body{max-width:890px;background:#faf8f1;color:#182f31;margin:4vw auto;padding:0 4vw;font:16px/1.55 system-ui}
h1,h2{font:normal 2.4em Georgia;margin:.5em 0}h2{font-size:1.8em}
small{letter-spacing:.14em;font-weight:700;color:#236d65}
section{border-top:1px solid #c4cdc7;margin:24px 0}
dl{display:flex;gap:14px;flex-wrap:wrap}dl div{flex:1;min-width:145px;background:#e5eee7;padding:15px}
dd{font:2em Georgia;margin:4px 0}table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
th,td{padding:7px;text-align:right;border-bottom:1px solid #d6dad4}th{font-size:.84em}
td:first-child,th:first-child{text-align:left}article{overflow:auto}
i{display:inline-block;height:8px;background:#b55838;margin-right:8px;border-radius:3px}
</style><small>DOBOOKS &nbsp; / &nbsp; ALIGNMENT BENCHMARK</small>
<h1>How closely do the cues agree?</h1>
<p>Each comparison uses an identical audio track and an unambiguous text span.
Signed values are Fast minus Precision. A positive value means Fast starts later.
Agreement alone cannot tell us which engine is more accurate.</p>''']
    for r in reports:
        m = r['agreement']
        parts.append('<section><h2>' + html.escape(r['case']) + '</h2><dl>')
        for name, key, unit in [('Compared spans','count',''), ('Median gap','median_abs_ms',' ms'),
                                ('95th percentile','p95_abs_ms',' ms'), ('Over 500 ms','over_500_ms','')]:
            value = f'{m[key]:,}{unit}' if m[key] is not None else '—'
            parts.append(f'<div><dt>{name}</dt><dd>{value}</dd></div>')
        parts.append('</dl><p>Precision had {precision_cues:,} cues and Fast had {fast_cues:,}. '
                     'We excluded {ambiguous_common:,} shared spans with multiple timings. '
                     '{precision_only:,} spans were unique to Precision and {fast_only:,} to Fast.</p>'.format(**r))
        if not r['labels']:
            parts.append('<p><b>No human labels yet.</b> Use the review CSV to measure accuracy.</p>')
        for group, engines in r['labels'].items():
            parts.append('<h3>Human reference · '+group+'</h3>')
            for engine, values in engines.items():
                parts.append(('<p><b>'+engine.title()+'</b> · {count} labels · median error '
                              '{median_abs_ms} ms · p95 error {p95_abs_ms} ms</p>').format(**values))
        parts.append('<article><table><tr><th>Track</th><th>Spans</th><th>Median gap (ms)</th>'
                     '<th>Signed (ms)</th><th>p95 (ms)</th><th>Over 500 ms</th></tr>')
        high = max(1, max(t['p95_abs_ms'] or 0 for t in r['tracks']))
        for t in r['tracks']:
            value = t['p95_abs_ms']
            bar = f'<i style="width:{90*value/high:.1f}px"></i>' if value else ''
            parts.append(('<tr><td>{track}</td><td>{count:,}</td><td>{median_abs_ms}</td>'
                          '<td>{median_signed_ms}</td><td>'+bar+'{p95_abs_ms}</td><td>{over_500_ms}</td></tr>')
                         .format(**t).replace('None','—'))
        parts.append('</table></article></section>')
    return '\n'.join(parts) + '<p>Track numbers and text offsets are zero-based. Gaps use cue starts.</p></html>'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pair', nargs=3, action='append', required=True, metavar=('ID','PRECISION','FAST'))
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--samples', type=int, default=48)
    parser.add_argument('--seed', type=int, default=71)
    parser.add_argument('--labels', type=Path)
    args = parser.parse_args()
    try:
        require(args.samples >= 1, 'Use at least one sample')
        cases = [p[0] for p in args.pair]
        require(len(set(cases)) == len(cases), 'Duplicate case ID')
        reports, reviews, labels = [], [], []
        if args.labels:
            with args.labels.open(encoding='utf-8-sig', newline='') as file:
                labels = list(csv.DictReader(file))
            require(all(row['case'] in cases for row in labels), 'Unknown case in labels')
        for name, precision, fast in args.pair:
            report, rows, data = compare(name, precision, fast, args.samples, args.seed)
            report['labels'] = score(data, [r for r in labels if r['case'] == name])
            reports.append(report)
            reviews.extend(rows)
            print(name, report['agreement'], 'ambiguous', report['ambiguous_common'])
        args.out.mkdir(exist_ok=True, parents=True)
        sheet = args.out / 'review.csv'
        require(not sheet.exists(), 'Review sheet exists. Select a fresh output directory to protect labels.')
        with sheet.open('x', newline='', encoding='utf-8') as file:
            writer = csv.DictWriter(file, fieldnames=['case','source_sha256','group','track','block_id',
                                  'start_utf16','end_utf16','seek_ms','human_start_ms'])
            writer.writeheader()
            writer.writerows(reviews)
        (args.out/'report.json').write_text(json.dumps(dict(schema=1, seed=args.seed, samples=args.samples,
                                                    cases=reports), indent=2)+'\n', encoding='utf-8')
        (args.out/'report.html').write_text(render(reports), encoding='utf-8')
    except (KeyError, TypeError, ValueError, OSError, zipfile.BadZipFile) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
