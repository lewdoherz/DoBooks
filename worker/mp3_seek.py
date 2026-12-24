"""Make constant-bitrate MP3 seeks accurate on Android without re-encoding audio."""
from __future__ import annotations

import mmap
from pathlib import Path
import shutil
import struct
import zipfile


def _tag_crc(data: bytes) -> int:
    """LAME tag CRC-16, including the MPEG frame header."""
    value = 0
    for byte in data:
        value ^= byte
        for _ in range(8):
            value = (value >> 1) ^ (0xA001 if value & 1 else 0)
    return value


def _seek_header(data) -> bytes | None:
    """Return a replacement prefix only for a verified MPEG-1 Layer III CBR file."""
    start = 0
    if data[:3] == b"ID3":
        if len(data) < 10 or max(data[6:10]) > 127:
            return None
        start = 10 + sum(v << (7 * (9 - i)) for i, v in enumerate(data[6:10], 6))
    if start > 16 * 1024 * 1024 or data[start:start + 2] != b"\xff\xfb" or len(data) < start + 4:
        return None
    rate = (44100, 48000, 32000, 0)[(data[start + 2] >> 2) & 3]
    kbps = (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0)[data[start + 2] >> 4]
    if not rate or not kbps:
        return None
    size = 144000 * kbps // rate
    first = start + size + ((data[start + 2] >> 1) & 1)
    tag = start + (21 if data[start + 3] >> 6 == 3 else 36)
    if (tag + 156 > first or first > len(data) or data[tag:tag + 8] != b"Info\x00\x00\x00\x0f"
            or data[tag + 120:tag + 124] != b"LAME" or any(data[tag + 156:first])):
        return None
    if _tag_crc(data[start:tag + 154]) != int.from_bytes(data[tag + 154:tag + 156], "big"):
        return None
    count, length = struct.unpack_from(">II", data, tag + 8)
    if not count or start + length > len(data) or not count * size <= start + length - first <= count * (size + 1):
        return None
    # Info alone is insufficient. Verify every frame's bitrate, rate and
    # padding before selecting the linear seek path. Leave VBR files intact.
    pos = first
    for _ in range(count):
        if (pos + 4 > len(data) or data[pos:pos + 2] != b"\xff\xfb"
                or (data[pos + 2] ^ data[start + 2]) & 0xFC):
            return None
        pos += size + ((data[pos + 2] >> 1) & 1)
    if pos != start + length:
        return None
    # Android interpolates the 100-entry, 8-bit Xing TOC even for CBR.
    # Omit only that optional field, preserving gapless data and frame offsets.
    prefix = data[:tag + 7] + b"\x0b" + data[tag + 8:tag + 16] + data[tag + 116:tag + 154]
    return prefix + _tag_crc(prefix[start:]).to_bytes(2, "big") + bytes(100)


def write_audio(archive: zipfile.ZipFile, source: Path, name: str) -> bool:
    """Write a track and report whether its MP3 seek table was removed."""
    prefix = None
    if source.suffix.lower() == ".mp3" and source.stat().st_size:
        with source.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
            prefix = _seek_header(data)
    if prefix is None:
        archive.write(source, name, compress_type=zipfile.ZIP_STORED)
        return False
    info = zipfile.ZipInfo.from_file(source, name)
    with source.open("rb") as stream, archive.open(info, "w") as out:
        out.write(prefix)
        stream.seek(len(prefix))
        shutil.copyfileobj(stream, out, length=1024 * 1024)
    return True
