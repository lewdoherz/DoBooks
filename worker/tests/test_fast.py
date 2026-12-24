"""Model-free checks for the Fast input and package boundary."""
from pathlib import Path
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import fast_alignment as fast


class FastTests(unittest.TestCase):
    def setUp(self):
        self.blocks = [
            dict(id="first", runs=[dict(text="😀 Intro.")]),
            dict(id="next", runs=[dict(text="“Don"), dict(text="’t!”  Next")]),
        ]
        self.text, self.starts = fast.input_text(self.blocks)

    def test_original_utf16_and_punctuation_across_styled_runs(self):
        self.assertEqual(self.starts, [0, 10])
        cues = fast.convert_cues([(40, 120, 10, 18)], self.blocks, self.starts, [200])
        self.assertEqual(cues, [dict(track=0, startMs=40, endMs=120, blockId="next", start=1, end=6)])

    def test_word_crosses_track_and_gap_stays_empty(self):
        cues = fast.convert_cues([(40, 120, 10, 18), (160, 200, 20, 24)],
                                 self.blocks, self.starts, [100, 130])
        self.assertEqual([(c["track"], c["startMs"], c["endMs"]) for c in cues],
                         [(0, 40, 100), (1, 0, 20), (1, 60, 100)])
        self.assertEqual(cues[2]["start"], 10)

    def test_invalid_boundaries_rejected(self):
        for row in [(10, 9, 0, 3), (0, 300, 0, 4), (40, 120, 7, 12), (0, 40, 20, 30)]:
            with self.subTest(row=row), self.assertRaises(ValueError):
                fast.convert_cues([row], self.blocks, self.starts, [200])

    def test_short_recording_and_unsupported_language(self):
        with self.assertRaisesRegex(ValueError, '135 seconds'):
            fast.align_fast(None, [], [134999], "auto", None)
        with patch.object(fast, 'engine_command', side_effect=ValueError('Language')) as launch:
            with self.assertRaises(ValueError):
                fast.align_fast(SimpleNamespace(language='ro'), [], [180000], 'auto', None)
            launch.assert_called_once_with('ro')
