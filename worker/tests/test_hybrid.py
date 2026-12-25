import copy
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'worker'))
sys.path.insert(0, str(root / 'scripts'))
from alignment import tokenize
from epub import Ebook
from hybrid import fill_gaps
import hybrid_benchmark as benchmark
import prepare


def fixture(text='🌱 Here, we go.'):
    blocks = [dict(id='s1', runs=[dict(text=text[:3]), dict(text=text[3:])])]
    fast = [dict(track=0, blockId='s1', start=a, end=b, startMs=i*300, endMs=i*300+200)
            for i, (_, a, b) in enumerate(tokenize(text))]
    precision = [dict(c, startMs=c['startMs']+30, endMs=c['endMs']+30) for c in fast]
    return blocks, precision, fast


class HybridTest(unittest.TestCase):
    def test_fill_between_fixed_anchors_only(self):
        blocks, reference, fast = fixture()
        self.assertEqual(reference[0]['start'], 3)  # UTF-16 units
        original = reference[::2]
        before = copy.deepcopy((original, fast))
        self.assertEqual(fill_gaps(blocks, original, fast), reference)
        self.assertEqual(before, (original, fast))
        self.assertEqual(fill_gaps(blocks, reference, fast), reference)
        self.assertEqual(fill_gaps(blocks, original[1:], fast), original[1:])
        self.assertEqual(fill_gaps(blocks, original, []), original)
        self.assertEqual(fill_gaps(blocks, [], fast), [])

    def test_no_partial_or_long_fills(self):
        blocks, ref, fast = fixture('a b c d e f g')
        for count in range(1, 5):
            pair = [ref[0], ref[count+1]]
            self.assertEqual(fill_gaps(blocks, pair, fast), ref[:count+2])
        original = [ref[0], ref[-1]]
        self.assertEqual(fill_gaps(blocks, original, fast), original)
        self.assertEqual(fill_gaps(blocks, original, fast[:2]+fast[3:]), original)

    def test_reject_unreliable_or_ambiguous_spans(self):
        blocks, ref, fast = fixture()
        pair = ref[::2]
        for i, fields in [
            (0, dict(startMs=240)), (0, dict(endMs=450)), (1, dict(track=1)),
            (1, dict(blockId='s2')), (1, dict(endMs=330)), (1, dict(start=4)),
            (1, dict(startMs=25)), (1, dict(endMs=760)), (2, dict(startMs=800)),
        ]:
            with self.subTest(i=i, change=fields):
                changed = copy.deepcopy(fast)
                changed[i].update(fields)
                self.assertEqual(fill_gaps(blocks, pair, changed), pair)
        for partial in [fast[1:], fast[:2], fast[:1]+fast[2:], fast[::-1]]:
            self.assertEqual(fill_gaps(blocks, pair, partial), pair)
        for dup in fast:
            self.assertEqual(fill_gaps(blocks, pair, fast+[dup]), pair)
        for changed in [pair+[pair[0]], [pair[0], dict(pair[1], track=1)],
                        [pair[0], dict(pair[1], blockId='s2')]]:
            self.assertEqual(fill_gaps(blocks, changed, fast), changed)

    def test_benchmark_hides_disjoint_spans_reproducibly(self):
        blocks, ref, fast = fixture('one two three four five six ' * 40)
        gaps = benchmark.select_spans(ref, 5, 19)
        self.assertEqual(gaps, benchmark.select_spans(ref, 5, 19))
        taken = [i for group in gaps.values() for gap in group
                 for i in range(gap.start-1, gap.stop+1)]
        self.assertEqual(len(taken), len(set(taken)))
        extra, results = benchmark.analyze(blocks, ref, fast, 5, 19)
        self.assertFalse(extra)
        for row in results:
            self.assertEqual(row['complete_gaps'], 5)
            self.assertEqual(row['recovered']['count'], 5*row['gap_size'])
            self.assertEqual(row['recovered']['p95_abs_ms'], 0)

    def test_human_labels_stay_independent(self):
        row = dict(source_sha256='a', track='0', block_id='s1', start_utf16='3',
                   end_utf16='7', human_start_ms='15')
        added = {(0, 's1', 3, 7): {'startMs': 35}}
        tracks = [{'durationMs': 500}]

        def review(*rows):
            return benchmark.score(rows, 'a', added, tracks)

        scores, absent = review(row)
        self.assertEqual((scores['median_signed_ms'], absent), (20, 0))
        scores, absent = review(dict(row, human_start_ms='absent'))
        self.assertEqual((scores['count'], absent), (0, 1))
        self.assertEqual(review(dict(row, human_start_ms=''))[0]['count'], 0)
        with self.assertRaises(ValueError):
            review(row, row)
        for change in [dict(human_start_ms='500'), dict(human_start_ms='-1'),
                       dict(track='-1'), dict(block_id='s2'), dict(source_sha256='b')]:
            with self.assertRaises(ValueError):
                review(dict(row, **change))

    def test_model_reviews_cannot_be_imported_as_human_labels(self):
        record = dict(source_sha256='c', track='0', block_id='r', start_utf16='3',
                      end_utf16='7', model_start_ms='18')
        args = ([record], 'c', {(0, 'r', 3, 7): {'startMs': 38}}, [{'durationMs': 300}])
        with self.assertRaises(ValueError):
            benchmark.score(*args)
        result, absent = benchmark.score(*args, field='model_start_ms')
        self.assertEqual(result['median_signed_ms'], 20)
        self.assertEqual(absent, 0)

    def test_review_counts_and_variant_exclusion(self):
        added = {(0, 'r', n, n+1): dict(startMs=100+n) for n in range(5)}
        rows = [dict(source_sha256='s', track='0', block_id='r', start_utf16=str(n),
                     end_utf16=str(n+1), model_start_ms=value)
                for n, value in enumerate(['80', 'absent', 'variant', '', '124'])]
        tracks = [dict(durationMs=200)]

        def review(labels):
            return benchmark.review_scores(labels, 's', added, tracks, 'model_start_ms')

        result = review(rows)
        self.assertEqual(result['timing']['count'], 2)
        self.assertEqual(result['timing']['median_abs_ms'], 20)
        self.assertEqual(result['timing']['median_signed_ms'], 0)
        self.assertEqual([result[k] for k in ('rows', 'absent', 'variants', 'uncertain')],
                         [5, 1, 1, 1])
        for invalid in [rows + [rows[3]], [dict(rows[3], track='2')],
                        [dict(rows[3], human_start_ms='12')], [dict(rows[3], model_start_ms='-1')],
                        [dict(rows[1], model_start_ms='maybe')]]:
            with self.assertRaises(ValueError):
                review(invalid)

    def test_review_sheet_refuses_duplicate_columns_or_empty_files(self):
        with TemporaryDirectory() as tmp:
            path = Path(tmp)/'sheet.csv'
            for text in ('', 'human_start_ms\n', 'human_start_ms,human_start_ms\n1,2\n'):
                path.write_text(text, encoding='utf-8')
                with self.assertRaises(ValueError):
                    benchmark.score_sheet(path, 's', {}, [], 'human_start_ms')

    def test_review_lead_in_hides_subsecond_predictions(self):
        self.assertEqual(benchmark.review_seek(5), 0)
        self.assertEqual(benchmark.review_seek(5102), benchmark.review_seek(5362))
        for onset in range(0, 32000, 7):
            seek = benchmark.review_seek(onset)
            self.assertEqual(seek % 1000, 0)
            self.assertLessEqual(seek, onset)
            self.assertLessEqual(onset-seek, 2500)

    def test_blind_session_coarsens_legacy_hints_and_rejects_mixed_rows(self):
        import csv
        import zipfile
        import listening_review

        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            package = root/'source.abook'
            with zipfile.ZipFile(package, 'w') as archive:
                archive.writestr('book.json', json.dumps(dict(
                    schemaVersion=1, tracks=[dict(path='a', durationMs=10000)], cues=[],
                    blocks=[dict(id='p', runs=[dict(text='one two')])])))
                archive.writestr('a', b'fixture')
            fingerprint = listening_review.read(package)[0]
            sheet = root/'review.csv'
            row = dict(source_sha256=fingerprint, track='0', block_id='p', start_utf16='0',
                       end_utf16='3', seek_ms='4321', human_start_ms='')

            def build(*rows):
                with sheet.open('w', newline='', encoding='utf8') as out:
                    writer = csv.DictWriter(out, fieldnames=list(rows[0]))
                    writer.writeheader()
                    writer.writerows(rows)
                with patch.object(listening_review, 'excerpt', return_value='clip'):
                    return listening_review.build(package, sheet, 101)

            data = build(row)
            self.assertEqual(data['items'][0]['row'][data['fields'].index('seek_ms')], '4000')
            self.assertEqual(build(dict(row, seek_ms='4000')), data)
            with self.assertRaises(ValueError):
                build(row, row)
            with self.assertRaises(ValueError):
                build(dict(row, model_start_ms='6440'))

    def run_preparation(self, failure=None):
        blocks, ref, fast = fixture()
        ebook = Ebook('Test', '', blocks, {}, [])
        with TemporaryDirectory() as tmp:
            folder = Path(tmp)
            audio, text = folder/'test.mp3', folder/'test.epub'
            audio.touch()
            text.touch()
            request = folder/'job.json'
            request.write_text(json.dumps(dict(audio=[str(audio)], ebook=str(text), engine='hybrid',
                                               output=str(folder/'test.abook'))))
            alignment = dict(matchedWords=2, recognizedWords=3, warnings=[])
            with (patch.object(prepare, 'read_epub', return_value=ebook),
                  patch.object(prepare, 'audio_duration', return_value=1000),
                  patch.object(prepare, 'transcribe', return_value=[]),
                  patch.object(prepare, 'align_transcripts', return_value=(ref[::2], alignment)),
                  patch.object(prepare, 'align_fast', side_effect=failure,
                               return_value=(fast, {'mappedAudioFraction': .7})),
                  patch.object(prepare, 'publish_archive', return_value=0) as publish,
                  patch.object(prepare, 'emit') as emit):
                prepare.prepare(request)
            book = publish.call_args.args[1]
            self.assertEqual(book['alignment']['matchedWords'], 2)
            self.assertEqual(book['alignment']['engine'], 'hybrid')
            self.assertEqual(emit.call_args.kwargs['hybridAdded'], len(book['cues'])-2)
            return book

    def test_recognition_counts_are_separate(self):
        book = self.run_preparation()
        self.assertEqual(book['alignment']['hybridAdded'], 1)
        self.assertEqual(book['alignment']['hybridMappedAudioFraction'], .7)
        self.assertEqual(book['cues'], fixture()[1])

    def test_fast_unavailable_keeps_precision(self):
        for reason in [ValueError('too short'), OSError('missing runtime')]:
            book = self.run_preparation(reason)
            self.assertTrue(book['alignment']['warnings'][0].startswith('Fast pass unavailable'))
            self.assertEqual(book['alignment']['hybridAdded'], 0)
            self.assertEqual(book['cues'], fixture()[1][::2])
