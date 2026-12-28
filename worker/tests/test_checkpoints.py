import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from checkpoints import Checkpoints
import prepare


class RecoveryTests(unittest.TestCase):
    def test_clip_overlap_does_not_abort_or_reorder_generated_words(self):
        # A clip ending at 997.82 overlaps three words of the next clip.
        values = [(996.08, 996.64), (997.06, 997.12), (997.12, 997.82),
                  (997.10, 997.28), (997.28, 997.50), (997.50, 997.88)]
        words = [dict(start=s, end=e, word=str(i)) for i, (s, e) in enumerate(values)]
        with self.assertRaisesRegex(prepare.PreparationError, "Unordered"):
            prepare.normalize_words(words, 999000, "supplied")
        kept = prepare.normalize_words(prepare.ordered_predictions(words), 999000, "generated")
        self.assertEqual([w["word"] for w in kept], ["0", "1", "3", "4", "5"])
        self.assertEqual(kept[2]["startMs"], 997100)

    def test_omit_minimum_even_when_one_prediction_jumps_ahead(self):
        values = [1, 10, 2, 3, 3.0001, 4, 2, 5]
        words = [dict(start=s, end=s+0.1, word=str(s)) for s in values]
        words.insert(0, dict(start=0, end=0.0001, word="zero"))
        self.assertEqual([w["start"] for w in prepare.ordered_predictions(words)], [1, 2, 3, 4, 5])
        self.assertEqual(prepare.ordered_predictions([]), [])

    @unittest.skipUnless(sys.platform == "win32", "Windows DPAPI")
    def test_windows_resume_encrypted_and_invalidated(self):
        with tempfile.TemporaryDirectory() as d, patch.dict(os.environ, LOCALAPPDATA=d):
            model = Path(d) / "model.bin"
            model.write_bytes(b"Model 1")
            companion = Path(d) / "model.onnx"
            companion.write_bytes(b"Timing")
            audio = Path(d) / "audio.wav"
            audio.write_bytes(b"Audio")
            request = {"model": d}
            for extra in ({"engine": "hybrid"}, {"action": "chapter"}, {"transcript": "x"}):
                self.assertIsNone(Checkpoints.open({**request, **extra}, companion, 2))
            self.assertIsNone(Checkpoints.open(request, companion, 1))
            cache = Checkpoints.open(request, companion, 2)
            key = cache.key(audio, 1000)
            words = [dict(word="distinctive", startMs=100, endMs=350)]
            self.assertTrue(cache.write(key, words, words))
            self.assertNotIn(b"distinctive", key.read_bytes())
            self.assertIsNone(cache.read(key, 200))
            self.assertEqual(cache.read(key, 1000), [words, words])
            self.assertNotEqual(Checkpoints.open(request, None, 2).key(audio, 1000), key)
            self.assertNotEqual(Checkpoints.open({**request, "language": "fr"}, companion, 2).key(audio, 1000), key)
            self.assertNotEqual(cache.key(audio, 1200), key)
            model.write_bytes(b"Model 2")
            self.assertNotEqual(Checkpoints.open(request, companion, 2).key(audio, 1000), key)
            audio.write_bytes(b"Different audio")
            new_key = cache.key(audio, 1000)
            self.assertNotEqual(new_key, key)
            new_key.write_bytes(key.read_bytes())
            self.assertIsNone(cache.read(new_key, 1000))
            key.write_bytes(b"interrupted")
            self.assertIsNone(cache.read(key, 1000))
            cache.finish()
            self.assertFalse(key.exists())
            self.assertFalse(new_key.exists())

    @unittest.skipUnless(sys.platform == "win32", "Windows DPAPI")
    def test_interrupted_retry_skips_finished_track(self):
        from types import SimpleNamespace
        import numpy as np
        with tempfile.TemporaryDirectory() as d, patch.dict(os.environ, LOCALAPPDATA=d):
            (Path(d) / "model.bin").write_bytes(b"local")
            request = {"model": d, "language": "fr"}
            paths = [Path(d) / f"{i}.wav" for i in range(2)]
            for p in paths:
                p.write_bytes(p.name.encode())
            word = SimpleNamespace(word="a", start=0.25, end=0.4)
            segment = SimpleNamespace(words=[word], end=0.4)
            engine = SimpleNamespace(transcribe=lambda *args, **kwargs: ([segment], None))
            samples = [(0, np.zeros(16000, dtype=np.float32))]
            with patch.dict(sys.modules, {"faster_whisper": SimpleNamespace(WhisperModel=lambda *a, **k: engine)}), \
                    patch.object(prepare, "audio_chunks", side_effect=[samples, OSError(), samples]) as decode, \
                    patch.object(prepare, "progress"):
                with self.assertRaises(OSError):
                    prepare.transcribe(paths, [1000, 1000], request, [], [])
                recovery = []
                result = prepare.transcribe(paths, [1000, 1000], request, [], recovery)
                self.assertEqual(len(result), 2)
                self.assertEqual(result[0], result[1])
                self.assertEqual(decode.call_count, 3)
                recovery[0].finish()
