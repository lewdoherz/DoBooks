"""Create an offline, prediction-free listening session from a benchmark sheet."""
import argparse
import base64
import csv
import hashlib
import io
import json
from pathlib import Path
import random
import wave
import zipfile

import av

if __package__:
    from .alignment_benchmark import read, require
else:
    from alignment_benchmark import read, require


def excerpt(source, start, length):
    """Cut existing narration to mono PCM, keeping the audio clock's origin."""
    rate = 16000
    with av.open(source) as media:
        stream = media.streams.audio[0]
        origin = stream.start_time or 0
        if start > 2000:
            media.seek(origin + int((start-2000)/1000/stream.time_base), stream=stream)
        resampler = av.AudioResampler(format='s16', layout='mono', rate=rate)
        pcm = bytearray()
        cursor = start*16
        limit = (start+length)*16

        def frames():
            for frame in media.decode(stream):
                yield from resampler.resample(frame)
            yield from resampler.resample(None)

        for frame in frames():
            require(frame.pts is not None, 'Audio has no seek timestamps')
            pos = round((frame.pts*frame.time_base-origin*stream.time_base)*rate)
            if pos+frame.samples <= cursor:
                continue
            require(pos <= cursor+32, 'Non-contiguous audio. Use a continuous recording.')
            if pos > cursor:
                pcm.extend(bytes(2*(pos-cursor)))
                cursor = pos
            end = min(limit, pos+frame.samples)
            pcm.extend(bytes(frame.planes[0])[2*(cursor-pos):2*(end-pos)])
            cursor = end
            if cursor >= limit:
                break
        require(len(pcm) > 0, 'No audio in this window')
    data = io.BytesIO()
    with wave.open(data, 'wb') as out:
        out.setparams((1, 2, rate, 0, 'NONE', ''))
        out.writeframes(pcm)
    return base64.b64encode(data.getvalue()).decode('ascii')


def build(package, sheet, seed):
    source, durations, _, _, _ = read(package)
    with sheet.open(encoding='utf-8-sig', newline='') as src:
        reader = csv.DictReader(src)
        rows = list(reader)
        fields = reader.fieldnames
    require(0 < len(rows) <= 150, 'Choose 1 to 150 review rows for one book')
    require(fields and len(fields) == len(set(fields)) and 'model_start_ms' not in fields,
            'Use a blank human sheet without model labels')
    seen = set()
    for row in rows:
        coord = (int(row['track']), row['block_id'], int(row['start_utf16']), int(row['end_utf16']))
        require(coord not in seen and None not in row, 'Duplicate or malformed review row')
        seen.add(coord)
        if 'group' not in fields:
            # Older Hybrid sheets used an exact two-second hint. Coarsen it
            # before choosing windows or including the row in a browser page.
            hint = int(row['seek_ms'])
            require(0 <= coord[0] < len(durations) and 0 <= hint < durations[coord[0]],
                    'Invalid seek position')
            row['seek_ms'] = str(min((hint+500)//1000, (durations[coord[0]]-1)//1000)*1000)
    require(all(r['source_sha256'] == source and r['human_start_ms'] == '' for r in rows),
            'Use a blank review sheet for this edition')
    randomizer = random.Random(seed)
    randomizer.shuffle(rows)
    items = []
    with zipfile.ZipFile(package) as archive:
        book = json.loads(archive.read('book.json'))
        blocks = {b['id']: ''.join(run['text'] for run in b['runs']).encode('utf-16-le')
                  for b in book['blocks']}
        for r in rows:
            track = int(r['track'])
            text = blocks[r['block_id']]
            a,b = int(r['start_utf16'])*2, int(r['end_utf16'])*2
            require(0 <= a < b <= len(text) and 0 <= track < len(durations), 'Invalid review coordinates')
            word = text[a:b].decode('utf-16-le')
            before = text[:a].decode('utf-16-le')[-60:]
            after = text[b:].decode('utf-16-le')[:60]
            seek = int(r['seek_ms'])
            require(0<=seek<durations[track], 'Invalid seek position')
            # Hide both the suggested seek time and the position within the window.
            start = max(0, min(durations[track]-5000, seek+randomizer.randint(-1400,950)))
            with archive.open(book['tracks'][track]['path']) as audio:
                clip = excerpt(audio, start, 5000)
            items.append(dict(word=word, before=before, after=after, clip=clip,
                              start=start, row=[r[key] for key in fields]))
    session = hashlib.sha256(json.dumps([source,seed,rows]).encode()).hexdigest()
    return dict(id=session,fields=fields,items=items)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('package',type=Path)
    parser.add_argument('sheet',type=Path)
    parser.add_argument('--seed',type=int,default=101)
    parser.add_argument('--out',type=Path,required=True)
    args = parser.parse_args()
    result = build(args.package, args.sheet, args.seed)
    template = Path(__file__).with_name('listening_review.html').read_text(encoding='utf-8')
    payload = json.dumps(result,ensure_ascii=True).replace('<',r'\u003c')
    args.out.parent.mkdir(parents=True,exist_ok=True)
    with args.out.open('x',encoding='utf-8') as stream:
        stream.write(template.replace('/*SESSION*/null',payload))
    print(f"Created {len(result['items'])} private review clips. Keep this file with your source book.")


if __name__ == '__main__':
    main()
