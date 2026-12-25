"""Measure recovery of hidden Precision timings, then export blind review samples."""
import argparse
import csv
from collections import Counter
import json
from itertools import pairwise
from pathlib import Path
import random
import sys
import zipfile

if __package__:
    from .alignment_benchmark import compare, metrics, require
else:
    from alignment_benchmark import compare, metrics, require

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'worker'))
from hybrid import fill_gaps, key


def select_spans(cues, count, seed):
    """Choose disjoint gaps without inspecting Fast or the hidden timings."""
    # Keep a visible word on each side and do not cross paragraphs or tracks.
    groups = {n: [] for n in range(1, 5)}
    randomizer = random.Random(seed)
    taken = set()
    ids = list(range(1, len(cues)-1))
    randomizer.shuffle(ids)
    for i in ids:
        sizes = [n for n, group in groups.items() if len(group) < count]
        if not sizes:
            break
        randomizer.shuffle(sizes)
        for n in sizes:
            stop = i + n
            if stop >= len(cues) or not taken.isdisjoint(range(i-1, stop+1)):
                continue
            window = cues[i-1:stop+1]
            if any(a['blockId'] != b['blockId'] or a['track'] != b['track'] or a['end'] > b['start']
                   for a,b in pairwise(window)):
                continue
            taken.update(range(i-1, stop+1))
            groups[n].append(range(i, stop))
            break
    return groups


def analyze(blocks, precision, fast, count, seed):
    groups = select_spans(precision, count, seed)
    omitted = {i for group in groups.values() for gap in group for i in gap}
    reduced = [c for i,c in enumerate(precision) if i not in omitted]
    rebuilt = fill_gaps(blocks, reduced, fast)
    known = set(map(key, reduced))
    replacements = {key(c): c for c in rebuilt if key(c) not in known}
    results = []
    for n, group in groups.items():
        errors = []
        complete = 0
        for gap in group:
            recovered = 0
            for i in gap:
                original = precision[i]
                check = replacements.get(key(original))
                if check is not None:
                    recovered += 1
                    errors.append(check['startMs']-original['startMs'])
            if recovered == n:
                complete += 1
        results.append(dict(gap_size=n, gaps=len(group), complete_gaps=complete,
                            withheld=n*len(group), recovered=metrics(errors)))
    combined = fill_gaps(blocks, precision, fast)
    counts = Counter(map(key, precision))
    require([c for c in combined if key(c) in counts] == precision, 'A Precision timing was altered')
    require(all((a['track'],a['endMs']) <= (b['track'],b['startMs']) for a,b in pairwise(combined)),
            'Overlapping output')
    extras = [c for c in combined if key(c) not in counts]
    require(len(set(map(key, extras))) == len(extras), 'Duplicate recovered span')
    return extras, results


def read_book(path):
    with zipfile.ZipFile(path) as f:
        return json.loads(f.read('book.json'))


def review_scores(labels, fingerprint, added, tracks, field='human_start_ms'):
    """Validate every row, including blanks. A different wording has no exact onset."""
    require(field in ('human_start_ms', 'model_start_ms'), 'Unknown reviewer type')
    other = 'model_start_ms' if field == 'human_start_ms' else 'human_start_ms'
    labeled, seen = [], set()
    absent = variants = uncertain = 0
    for row in labels:
        require(row.get('source_sha256') == fingerprint, 'Different source')
        require(isinstance(row.get(field), str) and other not in row and None not in row,
                f'Expected only {field} for labels')
        k = (int(row['track']), row['block_id'], int(row['start_utf16']), int(row['end_utf16']))
        require(k in added and k not in seen, 'Unknown or duplicate label')
        seen.add(k)
        value = row[field].strip().lower()
        if not value:
            uncertain += 1
        elif value == 'absent':
            absent += 1
        elif value == 'variant':
            variants += 1
        else:
            t = int(value)
            require(0 <= t < tracks[k[0]]['durationMs'], 'Label outside track')
            labeled.append(added[k]['startMs']-t)
    return dict(rows=len(seen), timing=metrics(labeled), absent=absent, variants=variants,
                uncertain=uncertain)


def score(labels, fingerprint, added, tracks, field='human_start_ms'):
    result = review_scores(labels, fingerprint, added, tracks, field)
    return result['timing'], result['absent']


def score_sheet(path, fingerprint, added, tracks, field):
    with path.open(encoding='utf-8-sig', newline='') as source:
        reader = csv.DictReader(source)
        headers = reader.fieldnames or []
        require(len(headers) == len(set(headers)), 'Duplicate CSV column')
        result = review_scores(reader, fingerprint, added, tracks, field)
        require(result['rows'] > 0, 'Empty label sheet')
        return result


def review_seek(onset):
    # The original fixed 2 s lead-in exposed the exact prediction in the CSV.
    # Give a rough location even if the reviewer inspects the exported rows.
    return max(0, ((onset+500)//1000-2)*1000)


def render(report):
    def fmt(value):
        return '—' if value is None else f'{value:,}'

    rows = []
    for row in report['hidden_precision_tests']:
        found = row['recovered']
        rows.append(
            f"<tr><th scope=row>{row['gap_size']}</th>"
            f"<td>{row['complete_gaps']:,} / {row['gaps']:,}</td>"
            f"<td>{found['count']:,} / {row['withheld']:,}</td>"
            f"<td>{fmt(found['median_abs_ms'])}</td>"
            f"<td>{fmt(found['p95_abs_ms'])}</td></tr>")
    human = report['human_reference']
    model_review = ''
    if 'model_reference' in report:
        model = report['model_reference']
        model_review = f"""<h2>Model-assisted listening review</h2>
<p>{model['count']} timed out of {report['model_rows']} rows · {report['model_not_spoken']} absent or substituted ·
{report['model_variants']} variants · {report['model_uncertain']} uncertain or unmarked. Median absolute error {fmt(model['median_abs_ms'])} ms ·
95th percentile {fmt(model['p95_abs_ms'])} ms.</p>
<p>Only words with a discernible onset enter these timing scores. Substituted or omitted
words are reported separately. This review needs human confirmation.</p>"""
    return f"""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>DoBooks · Hybrid evaluation</title>
<style>
body{{max-width:52rem;margin:auto;padding:clamp(1rem,4vw,3rem);background:#faf9f5;
color:#203433;font:1rem/1.6 system-ui}} h1,h2{{line-height:1.2;font-family:Georgia,serif}}
h1{{font-size:2.4rem}} h2{{margin:2rem 0 .5rem}} strong{{color:#036154}}
section{{overflow:auto}} table{{width:100%;border-collapse:collapse}}
td,th{{text-align:right;font-variant-numeric:tabular-nums;padding:.6rem;border-bottom:1px solid #bfd4cb}}
th:first-child{{text-align:left}}code{{overflow-wrap:anywhere}}small{{color:#486562}}
</style>
<main><small>DoBooks &nbsp; / &nbsp; Alignment benchmark</small>
<h1>Hybrid timing</h1>
<p><strong>{report['added']:,} additional estimates</strong> alongside
{report['precision_count']:,} unchanged Precision cues.
The combined package has {report['hybrid_count']:,} word timings.</p>
<h2>Hidden Precision timings</h2>
<p>For each gap size, the test removes known cues and checks how many Hybrid can restore.
The last two columns show absolute start-time differences among recovered words in milliseconds.
Agreement with Precision alone cannot establish accuracy.</p>
<section><table><thead><tr><th>Words per gap</th><th>Complete gaps</th>
<th>Recovered words</th><th>Median (ms)</th><th>95th (ms)</th></tr></thead>
<tbody>{''.join(rows)}</tbody></table></section>
{model_review}<h2>Human listening review</h2>
<p>{human['count']:,} timed out of {report['human_rows']:,} rows · {report['labeled_not_spoken']:,} absent or substituted ·
{report['human_variants']:,} variants · {report['human_uncertain']:,} uncertain or unmarked.
Median absolute error {fmt(human['median_abs_ms'])} ms · 95th percentile {fmt(human['p95_abs_ms'])} ms.</p>
<p>Enter track-relative onset times, <code>absent</code> or <code>variant</code> in the last column of
<code>review.csv</code>. Leave uncertain words blank. Run again with <code>--labels</code>
and a new output directory to score them.</p>
<small>Seed {report['seed']} · SHA-256 <code>{report['source_sha256']}</code></small></main></html>"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('precision', type=Path)
    parser.add_argument('fast', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--seed', type=int, default=80)
    parser.add_argument('--gaps', type=int, default=200, help='Per size, 1 to 4 missing words')
    parser.add_argument('--labels', type=Path)
    parser.add_argument('--model-labels', type=Path, help='Separate model_start_ms sheet')
    args = parser.parse_args()
    try:
        require(1 <= args.gaps <= 10000, 'Invalid gap count')
        base, _, _ = compare('case', args.precision, args.fast, 1)
        fingerprint = base['source_sha256']
        book, other = read_book(args.precision), read_book(args.fast)
        require(book.get('alignment', {}).get('engine') in (None, 'precision'),
                'First package must be Precision')
        require(other.get('alignment', {}).get('engine') == 'fast', 'Second package must be Fast')
        original = book['cues']
        extra, tests = analyze(book['blocks'], original, other['cues'], args.gaps, args.seed)
        added = {key(c):c for c in extra}
        result = dict(schema=2, source_sha256=fingerprint, seed=args.seed,
                      precision_count=len(original), added=len(extra),
                      hybrid_count=len(original)+len(extra), hidden_precision_tests=tests)
        for kind, path in [('human', args.labels), ('model', args.model_labels)]:
            if kind == 'model' and path is None:
                continue
            field = kind + '_start_ms'
            reviewed = (score_sheet(path, fingerprint, added, book['tracks'], field)
                        if path else review_scores([], fingerprint, added, book['tracks'], field))
            result[kind+'_reference'] = reviewed['timing']
            result[kind+'_rows'] = reviewed['rows']
            result[kind+'_variants'] = reviewed['variants']
            result[kind+'_uncertain'] = reviewed['uncertain']
            result['labeled_not_spoken' if kind == 'human' else 'model_not_spoken'] = reviewed['absent']
            if path:
                print(f"{kind.title()} review: {reviewed['timing']['count']} timed of {reviewed['rows']}, "
                      f"{reviewed['absent']} absent, {reviewed['variants']} variants, "
                      f"{reviewed['uncertain']} uncertain or unmarked")
        args.out.mkdir(parents=True, exist_ok=True)
        with (args.out/'review.csv').open('x', encoding='utf-8', newline='') as dest:
            writer = csv.writer(dest)
            writer.writerow(['source_sha256','track','block_id','start_utf16','end_utf16','seek_ms','human_start_ms'])
            for cue in random.Random(args.seed).sample(extra, min(60, len(extra))):
                writer.writerow([fingerprint,*key(cue),review_seek(cue['startMs']),''])
        (args.out/'report.json').write_text(json.dumps(result, indent=2)+'\n',encoding='utf-8')
        (args.out/'report.html').write_text(render(result), encoding='utf-8')
        print('Original cues retained:',len(original),'additional estimates:',len(extra))
        for r in tests:
            print(r['gap_size'],'word gap:',r['recovered']['count'],'of',r['withheld'],
                  'hidden cues recovered, median / p95 differences (ms):',
                  r['recovered']['median_abs_ms'],r['recovered']['p95_abs_ms'])
        print('Reference is Precision. Assess new estimates separately in review.csv.')
    except (ValueError, KeyError, OSError, TypeError, zipfile.BadZipFile) as exc:
        parser.error(str(exc))


if __name__ == '__main__':
    main()
