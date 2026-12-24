"""Offline tests for English timing and MP3 packaging. No model downloads."""
import io
from pathlib import Path
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import zipfile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import acoustic
import mp3_seek
import prepare
from prepare import align_transcripts


class AcousticTests(unittest.TestCase):
    def test_automatic_language_only_uses_english_timing_when_confident(self):
        samples = np.full(32000, 0.2, dtype=np.float32)
        with tempfile.TemporaryDirectory() as folder:
            timing = Path(folder) / "timing.onnx"
            timing.touch()
            for language, score, enabled in [("en", 0.95, True), ("de", 0.99, False), ("en", 0.5, False)]:
                engine = Mock()
                engine.model.is_multilingual = True
                engine.detect_language.return_value = (language, score, [])
                engine.transcribe.return_value = ([], None)
                batch = Mock()
                batch.transcribe.return_value = ([], None)
                whisper = SimpleNamespace(WhisperModel=Mock(return_value=engine),
                                          BatchedInferencePipeline=Mock(return_value=batch))
                with self.subTest(language=language, score=score), \
                        patch.dict(sys.modules, {"faster_whisper": whisper}), \
                        patch.object(prepare, "audio_chunks", return_value=[(0, samples)]), \
                        patch.object(prepare, "progress"), patch.object(acoustic, "load_model") as load, \
                        patch.object(acoustic, "emissions", return_value=np.zeros(100, dtype=int)):
                    prepare.transcribe([Path("test.wav")], [2000],
                                       {"model": folder, "englishTimingModel": str(timing)})
                    self.assertEqual(load.called, enabled)
                    self.assertEqual(batch.transcribe.called, enabled)
                    self.assertEqual(engine.transcribe.called, not enabled)
                    self.assertTrue(whisper.WhisperModel.call_args.kwargs["local_files_only"])

    def test_clips_retain_pauses_and_contiguous_offsets(self):
        samples = np.full(62 * 16000, 0.25, dtype=np.float32)
        samples[23 * 16000:24 * 16000] = 0
        clips = acoustic.speech_clips(samples)
        self.assertEqual(clips[0]["start"], 0)
        self.assertTrue(23 < clips[0]["end"] < 24)
        self.assertEqual(clips[-1]["end"], 62)
        self.assertTrue(all(a["end"] == b["start"] for a, b in zip(clips, clips[1:])))
        self.assertTrue(all(0 < clip["end"] - clip["start"] <= 30 for clip in clips))

    def test_center_crops_do_not_shift_or_duplicate_frames(self):
        class Session:
            def run(self, _, inputs):
                data = inputs["input_values"]
                frames = (data.shape[1] - 400) // 320 + 1
                return [np.ones((1, frames, 32), dtype=np.float32)]

        for length in [80, 400, 16_000 * 18, 16_000 * 36 + 640, 16_000 * 40]:
            labels = acoustic.emissions(Session(), np.zeros(length, np.float32))
            self.assertEqual(len(labels), max(0, (length - 400) // 320 + 1))

    def test_peak_matches_silence_and_chunk_local_word_boundaries(self):
        labels = np.zeros(90, dtype=int)
        for frame, word in [(10, "cat|"), (32, "dog|"), (50, "all|")]:
            for j, char in enumerate(word):
                labels[frame + 3 * j:frame + 3 * j + 2] = acoustic.VOCAB.index(char)
        expected = list(acoustic.acoustic_words(labels, 90000))
        self.assertEqual([word for word, _, _ in expected], ["cat", "dog", "all"])
        words = [{"startMs": 90000 + j * 400, "endMs": 90400 + j * 400, "word": w}
                 for j, w in enumerate(["Cat,", "dog", "all."])]
        n = acoustic.refine_english(words, labels, np.ones(28800, np.float32), 90000, 91800)
        self.assertEqual(n, 3)
        self.assertEqual([w["startMs"] for w in words], [90150, 90590, 90950])
        self.assertTrue(all(x["endMs"] <= y["startMs"] for x, y in zip(words, words[1:])))
        self.assertEqual(words[0]["word"], "Cat,")

    def test_recovery_requires_both_book_and_audio_neighbors(self):
        blocks = [{"id": "b", "kind": "p", "runs": [{"text": "one two three four five six seven"}]}]
        other = [{"word": w, "startMs": i * 300, "endMs": i * 300 + 150}
                 for i, w in enumerate("one two three four five six seven".split())]
        primary = other[:3] + other[4:]
        cues, stats = align_transcripts(blocks, [primary], [other])
        self.assertEqual([c["startMs"] for c in cues], [w["startMs"] for w in other])
        self.assertEqual(stats["additionalAcousticMatches"], 1)
        self.assertEqual(stats["matchedWords"], len(cues))
        other[3] = dict(other[3], startMs=650, endMs=730)
        cues, stats = align_transcripts(blocks, [primary], [other])
        self.assertEqual(stats["additionalAcousticMatches"], 0)
        self.assertEqual(len(cues), len(primary))
        self.assertEqual(acoustic.recover(cues, [dict(cues[1], track=1)], blocks), cues)


class SeekTests(unittest.TestCase):
    @staticmethod
    def fixture():
        # MPEG-1, 160 kbps at 44.1 kHz. Info frame plus two audio frames.
        frame = bytearray(522)
        frame[:4] = bytes.fromhex("fffba060")
        frame[36:52] = struct.pack(">4sIII", b"Info", 15, 2, 1567)
        frame[52:152] = bytes(range(100))
        frame[156:165] = b"LAME3.100"
        frame[190:192] = mp3_seek._tag_crc(frame[:190]).to_bytes(2, "big")
        return bytes(frame) + bytes.fromhex("fffba260") + bytes(519) + bytes.fromhex("fffba060") + bytes(518)

    def test_preserves_original_and_encoded_frames_removes_coarse_toc(self):
        mp3 = self.fixture()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "book.mp3"
            path.write_bytes(mp3)
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as package:
                self.assertTrue(mp3_seek.write_audio(package, path, "audio/000.mp3"))
            self.assertEqual(path.read_bytes(), mp3)
            with zipfile.ZipFile(buf) as package:
                result = package.read("audio/000.mp3")
        self.assertEqual(len(result), len(mp3))
        self.assertEqual(result[43], 11)
        self.assertEqual(result[56:90], mp3[156:190])
        self.assertEqual(result[522:], mp3[522:])
        self.assertEqual(mp3_seek._tag_crc(result[:90]), int.from_bytes(result[90:92], "big"))
        self.assertIsNone(mp3_seek._seek_header(result))

    def test_variable_rate_damaged_and_unrecognized_files_are_untouched(self):
        data = self.fixture()
        for variant in (data[:190], data[:-1], data.replace(b"Info", b"Xing"),
                        data.replace(b"LAME", b"abcd"), data[:524] + b"\x92" + data[525:],
                        data[:190] + b"\x00\x00" + data[192:]):
            self.assertIsNone(mp3_seek._seek_header(variant))

    def test_no_correction_reported_for_other_formats(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "unmodified.mp3"
            path.write_bytes(self.fixture().replace(b"Info", b"Xing"))
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as package:
                self.assertFalse(mp3_seek.write_audio(package, path, "audio/000.mp3"))
            with zipfile.ZipFile(buf) as package:
                self.assertEqual(package.read("audio/000.mp3"), path.read_bytes())
