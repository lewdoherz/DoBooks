import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import prepare


class ChapterTest(unittest.TestCase):
    def test_exact_decoded_samples_across_chunks(self):
        # A range spanning decoder boundaries must retain all and only the
        # requested samples. Inference timestamps are relative to the range.
        chunks = [(i, np.arange(i * 16000, (i + 1) * 16000)) for i in range(4)]
        with patch.object(prepare, 'audio_chunks', return_value=iter(chunks)):
            actual = [(t, data.copy()) for t, data in prepare.chapter_chunks(Path('a'), 985, 2100, 1)]
        self.assertEqual([t for t, _ in actual], [0, 1])
        np.testing.assert_array_equal(np.concatenate([data for _, data in actual]), np.arange(985 * 16, 2100 * 16))

    def test_only_selected_blocks_and_relative_times(self):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / 'timing.json'
            spec = dict(output=str(out), engine='precision', action='chapter',
                        audio=['a.wav'], ranges=[[500, 2100]],
                        blocks=[dict(kind='p', id='s', runs=[dict(text='Three clear words')])])
            words = [dict(word=w, startMs=i*300, endMs=i*300+200)
                     for i, w in enumerate('Three clear words'.split())]
            with patch.object(prepare, 'audio_duration', return_value=10000), \
                    patch.object(prepare, 'transcribe', return_value=[words]) as transcribe:
                prepare.reprocess_chapter(spec)
                self.assertEqual(transcribe.call_args.args[1], [1600])
                cues = json.loads(out.read_text())['cues']
                self.assertEqual([c['blockId'] for c in cues], ['s']*3)
                self.assertEqual([c['startMs'] for c in cues], [0, 300, 600])
                with self.assertRaises(prepare.PreparationError):
                    prepare.reprocess_chapter(spec)

    def test_no_match_or_invalid_limits_do_not_publish(self):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / 'timing.json'
            spec = dict(output=str(out), engine='precision', action='chapter',
                        audio=['a.wav'], blocks=[dict(kind='p', id='s', runs=[dict(text='Hi')])])
            with patch.object(prepare, 'audio_duration', return_value=5000), \
                    patch.object(prepare, 'transcribe', return_value=[[]]) as transcribe:
                for ranges in ([], [[0, 0]], [[-100, 5]], [[100, 7000]], [[1,2],[3,4]], [[1.1, 2]]):
                    with self.assertRaises(prepare.PreparationError):
                        prepare.reprocess_chapter(dict(spec, ranges=ranges))
                transcribe.assert_not_called()
                with self.assertRaisesRegex(prepare.PreparationError, 'No matches'):
                    prepare.reprocess_chapter(dict(spec, ranges=[[0, 4500]]))
                self.assertFalse(out.exists())
