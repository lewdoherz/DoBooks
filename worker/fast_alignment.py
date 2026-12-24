"""Offline Libri matcher bridge. Only metadata, text and PCM cross the local pipe."""
from __future__ import annotations

from bisect import bisect_right
from itertools import accumulate
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys

from alignment import tokenize


def engine_command(language):
    root = (Path(sys.executable).parent if getattr(sys, 'frozen', False)
            else Path(__file__).parent / 'build') / 'fast'
    private = root / 'java/bin/java.exe'
    java = str(private) if private.is_file() else shutil.which('java')
    if not java or not all((root / name).is_file() for name in ('align.jar', 'kotlin-stdlib.jar')):
        raise ValueError('Fast engine missing. Install the full Windows package or run scripts/build_fast.ps1 -BundleJava.')
    if not re.fullmatch(r'[a-zA-Z]{2,8}([-_][a-zA-Z0-9]{1,8})*', language):
        raise ValueError('Enter a language code such as en or es.')
    jars = os.pathsep.join(str(root / name) for name in ('align.jar', 'kotlin-stdlib.jar'))
    native = root
    if os.name == 'nt':
        import ctypes
        if not ctypes.windll.kernel32.IsProcessorFeaturePresent(37):  # SSE4.1
            native = root / 'portable'
    return [java, '-Xmx1024m', '-Djava.util.concurrent.ForkJoinPool.common.parallelism=' +
            str(min(7, max(1, (os.cpu_count() or 2) - 1))), f'-Djava.library.path={native}',
            '-cp', jars, 'AlignKt', language]


def pcm(path, duration):
    import av
    want = duration * 16
    total = 0
    with av.open(str(path)) as container:
        resampler = av.AudioResampler(format='s16', layout='mono', rate=16000, frame_size=65536)
        def frames():
            for frame in container.decode(audio=0):
                yield from resampler.resample(frame)
            yield from resampler.resample(None)
        for frame in frames():
            if total < want:
                yield memoryview(frame.planes[0])[:2 * min(frame.samples, want - total)]
            total += frame.samples
    if not total or abs(total - want) > 16000:
        raise ValueError(f'Decoded duration disagrees with {path.name}. Check the file or use Precision.')
    if total < want:
        yield bytes(2 * (want - total))


def input_text(blocks):
    text = []
    starts = []
    offset = 0
    for block in blocks:
        starts.append(offset)
        line = ''.join(run['text'] for run in block['runs']) + '\n'
        offset += len(line.encode('utf-16-le')) // 2
        text.append(line)
    return ''.join(text), starts


def convert_cues(rows, blocks, starts, durations):
    # One whitespace word may contain several lexical tokens. Trim only its
    # outside punctuation, without normalizing or rewriting the source text.
    bases = list(accumulate(durations, initial=0))
    encoded = [b''.join(run['text'].encode('utf-16-le') for run in b['runs']) for b in blocks]
    cues = []
    for first, last, a, b in rows:
        block = bisect_right(starts, a) - 1
        if block < 0 or first < 0 or first >= last or last > bases[-1]:
            raise ValueError('Fast returned an invalid time or text offset.')
        start, end = a - starts[block], b - starts[block]
        if start >= end or 2 * end > len(encoded[block]):
            raise ValueError('Fast returned a word outside the ebook block.')
        tokens = list(tokenize(encoded[block][2 * start:2 * end].decode('utf-16-le')))
        if not tokens:
            continue
        track = bisect_right(bases, first) - 1
        while first < last:
            stop = min(last, bases[track + 1])
            cues.append(dict(track=track, startMs=first - bases[track], endMs=stop - bases[track],
                             blockId=blocks[block]['id'], start=start + tokens[0][1], end=start + tokens[-1][2]))
            first = stop
            track += 1
    return cues


def align_fast(ebook, audio, durations, language, progress):
    if sum(durations) < 135000:
        raise ValueError('Fast needs at least 135 seconds of narration. Use Precision for short recordings.')
    if sum(durations) > 190 * 3600000:
        raise ValueError('Fast supports up to 190 hours per book. Split the book or use Precision.')
    if language == 'auto':
        language = ebook.language or 'und'
    command = engine_command(language)
    text, starts = input_text(ebook.blocks)
    data = text.encode('utf-8')
    progress(f'Fast acoustic matching ({language}). No transcription or model download.', 0.13)
    rows = []
    diagnostics = []
    share = None
    total = sum(durations) * 32
    sent = 0
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0)) as child:
        try:
            try:
                with child.stdin as pipe:
                    pipe.write(struct.pack('>i', len(data)))
                    pipe.write(data)
                    pipe.write(struct.pack('>q', total // 2))
                    for i, (path, duration) in enumerate(zip(audio, durations)):
                        progress(f'Analyzing track {i + 1}/{len(audio)}', 0.13 + 0.38 * sent / total)
                        for chunk in pcm(path, duration):
                            pipe.write(chunk)
                            sent += len(chunk)
            except BrokenPipeError:
                pass  # Read the engine's explanation below.
            for line in child.stdout:
                line = line.decode('utf-8', errors='replace').strip()
                if line.startswith('cue '):
                    rows.append(tuple(map(int, line.split()[1:])))
                elif line.startswith('share '):
                    share = float(line.split()[1])
                elif line.startswith('progress '):
                    progress('Matching narration to ebook', 0.52 + 0.0034 * int(line.split()[1]))
                elif line.startswith('rows '):
                    progress(f'Finding matching passages ({line.split()[1]})', 0.52)
                elif len(diagnostics) < 3:
                    diagnostics.append(line[:300])
            if child.wait() or sent != total or share is None or not 0.30 <= share <= 1 or not rows:
                raise ValueError('Fast alignment failed. ' + ' '.join(diagnostics))
        except BaseException:
            if child.poll() is None:
                child.kill()
            raise
    progress('Indexing estimated word timings', 0.87)
    cues = convert_cues(rows, ebook.blocks, starts, durations)
    if not cues:
        raise ValueError('No matching words found. Check the edition or use Precision.')
    return cues, dict(engine='fast', matchedWords=len(cues), mappedAudioFraction=share,
                      language=language, warnings=['Fast estimates word positions from speech patterns. Gaps may remain.'])
