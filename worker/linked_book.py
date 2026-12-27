"""Load two installed standalone editions into the normal preparation pipeline."""
from __future__ import annotations

from hashlib import sha256
import json
from pathlib import Path
import re
import stat

from epub import Ebook


def _manifest(path: Path, expected: str, kind: str) -> dict:
    if path.name != "book.json" or path.stat().st_size > 64 * 1024**2:
        raise ValueError("Invalid installed manifest")
    data = path.read_bytes()
    if sha256(data).hexdigest() != expected:
        raise ValueError("A linked book changed. Reopen its editions and try again.")
    book = json.loads(data)
    if (book["schemaVersion"] != 1 or book["format"] != kind or book["cues"]
            or not book["id"] or bool(book["blocks"]) != (kind == "ebook")
            or bool(book["tracks"]) != (kind == "audiobook")):
        raise ValueError("Choose a standalone ebook and a standalone audiobook")
    return book


def _asset(root: Path, name: str, folder: str, extensions: set[str]) -> Path:
    if (not name.startswith(folder + "/") or not re.fullmatch(r"[\w./ -]+", name)
            or Path(name).suffix.lower() not in extensions):
        raise ValueError("Invalid linked media path")
    path = root
    for part in name.split("/"):
        if (not part or part.endswith((" ", ".")) or
                re.fullmatch(r"(?i:con|prn|aux|nul|com\d|lpt\d)(\..*)?", part)):
            raise ValueError("Unsafe linked media path")
        path /= part
        if path.is_symlink() or getattr(path.lstat(), "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError("Linked media cannot use file redirects")
    if not path.resolve().is_relative_to(root) or not path.is_file():
        raise ValueError("Missing linked media")
    return path.resolve()


def load_linked(ebook_path: Path, audio: list[Path], linked: dict) -> tuple[Ebook, list[dict]]:
    manifest = Path(linked["audioManifest"]).resolve()
    text = _manifest(ebook_path, linked["textHash"], "ebook")
    sound = _manifest(manifest, linked["audioHash"], "audiobook")
    if text["id"] == sound["id"]:
        raise ValueError("The linked books have the same ID")
    tracks = sound["tracks"]
    if audio != [_asset(manifest.parent, t["path"], "audio", {".m4a", ".m4b", ".mp3", ".wav"})
                 for t in tracks]:
        raise ValueError("The linked recordings or their order changed")
    images = {}
    remaining = 256 * 1024**2
    used = set()
    for block in text["blocks"]:
        name = block.get("image")
        if name is None or name in images:
            continue
        path = _asset(ebook_path.parent, name, "images", {".jpg", ".jpeg", ".png", ".webp", ".gif"})
        if name.casefold() in used or path.stat().st_size > remaining:
            raise ValueError("Duplicate or oversized linked illustrations")
        used.add(name.casefold())
        images[name] = path.read_bytes()
        remaining -= len(images[name])
    title = linked.get("title") or text["title"]
    author = linked.get("author") or text["author"] or sound["author"]
    if not title.strip() or max(len(title), len(author)) > 4096:
        raise ValueError("Invalid linked book details")
    return Ebook(title, author, text["blocks"], images, []), tracks


def linked_track(source: dict, duration: int) -> dict:
    result = {"title": source["title"]}
    chapters = source.get("chapters", [])
    previous = -1
    for chapter in chapters:
        start = chapter["startMs"]
        if (type(start) is not int or not previous < start < duration or
                not chapter["title"].strip() or len(chapter["title"]) > 512):
            raise ValueError("Audio chapters no longer match the recording")
        previous = start
    if chapters:
        result["chapters"] = chapters
    return result
