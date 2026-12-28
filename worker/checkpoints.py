"""Short-lived, per-user recovery for interrupted multi-track Precision jobs."""
from __future__ import annotations

import ctypes
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import zlib

_VERSION = "precision-v1"
_LIFETIME = 7 * 86400


def _protect(data: bytes, encrypt: bool) -> bytes:
    """Windows DPAPI. Never write unprotected speech, even on a failed save."""
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.c_void_p)]

    buffer = ctypes.create_string_buffer(data)
    source, result = Blob(len(data), ctypes.addressof(buffer)), Blob()
    api = ctypes.windll.crypt32
    method = api.CryptProtectData if encrypt else api.CryptUnprotectData
    if not method(ctypes.byref(source), None, None, None, None, 1, ctypes.byref(result)):
        raise ctypes.WinError()
    try:
        return ctypes.string_at(result.data, result.size)
    finally:
        ctypes.windll.kernel32.LocalFree(ctypes.c_void_p(result.data))


def _hash(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def _valid(words, duration):
    if not isinstance(words, list):
        return False
    previous = -1
    for item in words:
        if not isinstance(item, dict) or not isinstance(item.get("word"), str):
            return False
        start, end = item.get("startMs"), item.get("endMs")
        if not (type(start) is int and type(end) is int and previous <= start < end <= duration):
            return False
        previous = start
    return True


class Checkpoints:
    @classmethod
    def open(cls, request, companion, count):
        if (sys.platform != "win32" or count < 2 or not os.getenv("LOCALAPPDATA")
                or request.get("action") == "chapter" or request.get("transcript")
                or request.get("engine", "precision") != "precision"):
            return None
        model = Path(request["model"])
        if not (model / "model.bin").is_file():
            return None  # A model ID alone does not identify its weights.
        try:
            root = Path(os.environ["LOCALAPPDATA"]) / "DoBooks" / "Preparation"
            root.mkdir(parents=True, exist_ok=True)
            now = time.time()
            for path in root.glob("track-*"):
                if path.is_file() and now - path.stat().st_mtime > _LIFETIME:
                    path.unlink(missing_ok=True)
            files = {p.name: _hash(p) for p in model.iterdir() if p.is_file()
                     and p.suffix.lower() in (".json", ".bin", ".txt", ".model")}
            settings = [_VERSION, files, _hash(companion) if companion else None,
                        request.get("device", "cpu"), request.get("computeType", "int8"),
                        request.get("language", "auto")]
            return cls(root, json.dumps(settings, sort_keys=True))
        except OSError:
            return None  # Lack of local cache space must not prevent preparation.

    def __init__(self, root, settings):
        self.root, self.settings = root, settings
        self.used = set()

    def key(self, audio, duration):
        try:
            data = f"{self.settings}:{duration}:{_hash(audio)}"
            name = hashlib.sha256(data.encode()).hexdigest()
            path = self.root / f"track-{name}.bin"
            self.used.add(path)
            return path
        except OSError:
            return None

    @staticmethod
    def read(path, duration):
        if path is None:
            return None
        try:
            payload = json.loads(zlib.decompress(_protect(path.read_bytes(), False)))
            if (isinstance(payload, list) and len(payload) == 3 and payload[0] == path.name
                    and all(_valid(words, duration) for words in payload[1:])):
                return payload[1:]
        except (OSError, ValueError, zlib.error):
            pass
        return None

    def write(self, path, words, secondary):
        if path is None:
            return False
        temporary = None
        try:
            raw = json.dumps([path.name, words, secondary], separators=(",", ":")).encode()
            data = _protect(zlib.compress(raw, 1), True)
            with tempfile.NamedTemporaryFile(dir=self.root, prefix="track-", delete=False) as f:
                temporary = Path(f.name)
                f.write(data)
            temporary.replace(path)
            return True
        except OSError:
            if temporary:
                self.discard(temporary)
            return False

    @staticmethod
    def discard(path):
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass

    def finish(self):
        for path in self.used:
            self.discard(path)
