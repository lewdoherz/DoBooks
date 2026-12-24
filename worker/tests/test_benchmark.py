import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
import zipfile


spec = importlib.util.spec_from_file_location(
    'benchmark', Path(__file__).resolve().parents[2] / 'scripts/alignment_benchmark.py')
bench = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bench)


class BenchmarkTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.p = self.package('p', [(0, 500), (1, 1300), (2, 2200)])
        self.f = self.package('f', [(0, 300), (1, 1380), (2, 2900)])

    def package(self, name, cues, media=b'fixture', text='word'):
        path = self.root / (name + '.abook')
        book = dict(schemaVersion=1, tracks=[dict(path='track', durationMs=4000)],
                    blocks=[dict(id='b1', runs=[dict(text=text)])],
                    cues=[dict(track=0, blockId='b1', start=i, end=i+1,
                               startMs=t, endMs=t+50) for i,t in cues])
        with zipfile.ZipFile(path, 'w') as z:
            z.writestr('book.json', json.dumps(book))
            z.writestr('track', media)
        return path

    def test_metrics_and_repeatability(self):
        r, rows, data = bench.compare('sample', self.p, self.f, 2)
        self.assertEqual(r['agreement'], dict(count=3, median_abs_ms=200, p95_abs_ms=700,
                                             median_signed_ms=80, over_500_ms=1))
        self.assertEqual(rows, bench.compare('sample', self.p, self.f, 2)[1])
        self.assertEqual(bench.score(data, rows), {})
        self.assertNotIn('word', bench.render([dict(r, labels={})]))

    def test_labels_are_bound_and_outliers_are_separate(self):
        _, rows, data = bench.compare('sample', self.p, self.f)
        rows[0]['human_start_ms'] = '440'
        rows[1].update(group='outlier', human_start_ms='1380')
        errors = bench.score(data, rows)
        self.assertEqual(errors['sample']['fast']['median_abs_ms'], 140)
        self.assertEqual(errors['sample']['precision']['median_abs_ms'], 60)
        self.assertEqual(errors['outlier']['fast']['median_abs_ms'], 0)
        with self.assertRaises(ValueError):
            bench.score(data, rows + rows)
        rows[0]['source_sha256'] = 'unknown'
        with self.assertRaises(ValueError):
            bench.score(data, rows)

    def test_ambiguous_and_disjoint_spans(self):
        f = self.package('f', [(1, 30), (1, 200), (3, 600)])
        r, rows, _ = bench.compare('case', self.p, f)
        self.assertEqual((r['ambiguous_common'], r['precision_only'], r['fast_only']), (1,2,1))
        self.assertEqual(rows, [])
        self.assertIsNone(r['agreement']['p95_abs_ms'])

    def test_mismatches_and_bounds(self):
        for f in [self.package('a', [], media=b'other'), self.package('b', [], text='other'),
                  self.package('c', [(4, 0)]), self.package('d', [(1, 3990)]),
                  self.package('e', [(1, 20), (2, 25)]), self.package('g', [(0, 1)], text='😀')]:
            with self.assertRaises(ValueError):
                bench.compare('case', self.p, f)
