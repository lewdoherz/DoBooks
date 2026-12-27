from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile

from test_worker import block, make_wav, prepare


class LinkedBookTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.text = self.root / "ebook" / "book.json"
        self.audio = self.root / "sound" / "book.json"
        self.output = self.root / "edition.abook"
        self.request = self.root / "request.json"
        self.notes = self.root / "words.json"
        picture = self.text.parent / "images/0.png"
        picture.parent.mkdir(parents=True)
        picture.write_bytes(b"illustration")
        self.blocks = [block("Alpha beta gamma"), block("", "b1", "image"), block("Delta epsilon zeta", "b2")]
        self.blocks[0]["runs"][0]["italic"] = True
        self.blocks[1]["image"] = "images/0.png"
        tracks = []
        paths = []
        for i in (1, 0):
            name = f"audio/{i}.wav"
            path = self.audio.parent / name
            path.parent.mkdir(parents=True, exist_ok=True)
            make_wav(path, seconds=2)
            paths.append(str(path))
            tracks.append(dict(path=name, title=f"Track {i}", durationMs=2000,
                               chapters=[dict(startMs=500, title="Opening")]))
        self.sound = dict(id="sound", schemaVersion=1, format="audiobook", blocks=[], tracks=tracks, cues=[])
        self.notes.write_text(json.dumps([[dict(word=w, start=i*.4, end=i*.4+.2) for i, w in enumerate(line.split())]
                                         for line in ["Alpha beta gamma", "Delta epsilon zeta"]]))
        self.job = dict(ebook=str(self.text), audio=paths, output=str(self.output), transcript=str(self.notes),
                        linked=dict(title="Edited title", author="Writer", audioManifest=str(self.audio)))
        self.save()

    def save(self):
        self.text.write_text(json.dumps(dict(id="text", schemaVersion=1, format="ebook", blocks=self.blocks, tracks=[], cues=[])))
        self.audio.write_text(json.dumps(self.sound))
        self.job["linked"].update(textHash=sha256(self.text.read_bytes()).hexdigest(),
                                  audioHash=sha256(self.audio.read_bytes()).hexdigest())
        self.request.write_text(json.dumps(self.job))

    def test_prepare_installed(self):
        originals = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        if exe := os.getenv("DOBOOKS_WORKER_TEST_EXE"):
            subprocess.run([exe, "--request", str(self.request)], check=True, timeout=90)
        else:
            prepare.prepare(self.request)
        with zipfile.ZipFile(self.output) as archive:
            result = json.loads(archive.read("book.json"))
            self.assertNotIn(result["id"], ["text", "sound"])
            self.assertEqual(result["title"], "Edited title")
            self.assertEqual(result["author"], "Writer")
            self.assertEqual(result["blocks"], self.blocks)
            self.assertEqual(archive.read("images/0.png"), b"illustration")
            self.assertEqual([t["title"] for t in result["tracks"]], ["Track 1", "Track 0"])
            self.assertEqual(result["tracks"][0]["chapters"][0]["title"], "Opening")
            self.assertEqual(len(result["cues"]), 6)
        for path, data in originals.items():
            self.assertEqual(path.read_bytes(), data)
        with self.assertRaises(ValueError):
            prepare.prepare(self.request)

    def test_reject_bad_link(self):
        self.audio.write_bytes(b"{}")
        with self.assertRaisesRegex(ValueError, "changed"):
            prepare.prepare(self.request)
        self.job["audio"].reverse()
        self.save()
        with self.assertRaisesRegex(ValueError, "order"):
            prepare.prepare(self.request)
        self.job["audio"].reverse()
        for name in ["images/../book.json", "images/../images/0.png", "images\\0.png", "audio/1.wav"]:
            self.blocks[1]["image"] = name
            self.save()
            with self.assertRaises(ValueError):
                prepare.prepare(self.request)
        self.assertFalse(self.output.exists())
