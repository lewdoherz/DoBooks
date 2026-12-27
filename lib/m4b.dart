import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'book.dart';

// Import only optional chapter metadata. Never buffer the audio or follow
// external media references. Damaged tables fall back to the track list.
List<AudioChapter> readM4bChapters(File file, int durationMs) {
  final handle = file.openSync();
  try {
    final length = handle.lengthSync();
    final media = <(int, int)>[];
    _Box? movie;
    for (int pos = 0, count = 0; pos + 8 <= length && count < 8192; count++) {
      handle.setPositionSync(pos);
      final header = ByteData.sublistView(handle.readSync(16));
      var size = header.getUint32(0);
      final type = header.getUint32(4);
      final skip = size == 1 ? 16 : 8;
      if (size == 1) size = header.getUint64(8);
      if (size == 0) size = length - pos;
      if (size < skip || size > length - pos) return const [];
      if (type == 0x6d6f6f76 && size <= 16 * 1024 * 1024 && movie == null) {
        handle.setPositionSync(pos + skip);
        movie = _Box(handle.readSync(size - skip));
      } else if (type == 0x6d646174) {
        media.add((pos + skip, pos + size));
      }
      pos += size;
    }
    if (movie == null) return const [];
    List<AudioChapter> optional(List<AudioChapter> Function() parse) {
      try {
        final chapters = parse();
        var last = -1;
        for (final chapter in chapters) {
          if (chapter.startMs <= last ||
              chapter.startMs >= durationMs ||
              chapter.title.isEmpty) {
            return const [];
          }
          last = chapter.startMs;
        }
        return chapters;
      } on RangeError {
        return const [];
      } on FormatException {
        return const [];
      } on StateError {
        return const [];
      }
    }

    final moov = movie;
    final nero = optional(() => _nero(moov.one('udta').one('chpl')));
    final qt = optional(() => _quickTime(moov, handle, media));
    // The Nero count and individual title lengths are only one byte.
    return qt.length >= nero.length && qt.isNotEmpty ? qt : nero;
  } on RangeError {
    return const [];
  } finally {
    handle.closeSync();
  }
}

class _Box {
  final Uint8List bytes;
  late final data = ByteData.sublistView(bytes);
  _Box(this.bytes);
  int u32(int at) => data.getUint32(at);
  String label(int pos) => String.fromCharCodes(bytes.sublist(pos, pos + 4));
  _Box one(String name) => children(name).first;
  Iterable<_Box> children(String name) sync* {
    for (int i = 0, n = 0; i + 8 <= bytes.length && n < 4096; n++) {
      var size = u32(i);
      final skip = size == 1 ? 16 : 8;
      if (size == 1) size = data.getUint64(i + 8);
      if (size == 0) size = bytes.length - i;
      if (size < skip || size > bytes.length - i) throw const FormatException();
      if (label(i + 4) == name) {
        yield _Box(Uint8List.sublistView(bytes, i + skip, i + size));
      }
      i += size;
    }
  }
}

String _title(List<int> raw) {
  if (raw.length > 2048) throw const FormatException();
  final String value;
  if (raw.length >= 2 && raw.first == 254 && raw[1] == 255) {
    value = String.fromCharCodes([
      for (int i = 2; i + 1 < raw.length; i += 2) (raw[i] << 8) + raw[i + 1],
    ]);
  } else {
    value = utf8.decode(raw);
  }
  final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
  if (clean.length > 512) throw const FormatException();
  return clean;
}

List<AudioChapter> _nero(_Box box) {
  final result = <AudioChapter>[];
  var p = box.bytes.first == 0 ? 4 : 8;
  final count = box.bytes[p++];
  for (int i = 0; i < count; i++) {
    final ms = box.data.getUint64(p) ~/ 10000;
    if (ms < 0) throw const FormatException();
    final length = box.bytes[p + 8];
    p += 9;
    result.add(AudioChapter(ms, _title(box.bytes.sublist(p, p + length))));
    p += length;
  }
  return result;
}

// A QuickTime chapter track is a referenced text track. Decode sample times,
// sizes and chunk boundaries separately, including multiple samples per chunk.
List<AudioChapter> _quickTime(
  _Box movie,
  RandomAccessFile file,
  List<(int, int)> media,
) {
  final tracks = movie.children('trak').take(64).toList();
  final refs = <int>{};
  for (final track in tracks) {
    for (final ref in track.children('tref')) {
      for (final ids in ref.children('chap')) {
        for (int i = 0; i + 4 <= ids.bytes.length && i < 256; i += 4) {
          refs.add(ids.u32(i));
        }
      }
    }
  }
  if (refs.isEmpty) return const [];
  final track = tracks.firstWhere((t) {
    final head = t.one('tkhd');
    return refs.contains(head.u32(head.bytes.first == 1 ? 20 : 12));
  });
  final mdia = track.one('mdia');
  if (!{'text', 'sbtl'}.contains(mdia.one('hdlr').label(8))) return const [];
  final mdhd = mdia.one('mdhd');
  final scale = mdhd.u32(mdhd.bytes.first == 1 ? 20 : 12);
  if (scale == 0) return const [];
  final samples = mdia.one('minf').one('stbl');
  final times = samples.one('stts'),
      sizes = samples.one('stsz'),
      chunks = samples.one('stsc');
  final wide = samples.children('co64').firstOrNull;
  final offsets = wide ?? samples.one('stco');
  final count = sizes.u32(8);
  if (count == 0 ||
      count > 4096 ||
      times.u32(4) > count ||
      chunks.u32(4) > count ||
      chunks.u32(4) == 0 ||
      chunks.u32(8) != 1 ||
      offsets.u32(4) > count) {
    return const [];
  }
  final starts = <int>[];
  var ticks = 0;
  for (int i = 0; i < times.u32(4); i++) {
    final n = times.u32(8 + 8 * i), delta = times.u32(12 + 8 * i);
    if (starts.length + n > count) throw const FormatException();
    for (int j = 0; j < n; j++) {
      starts.add(ticks * 1000 ~/ scale);
      ticks += delta;
    }
  }
  if (starts.length != count) return const [];
  final out = <AudioChapter>[];
  int run = 0;
  for (int i = 0; i < offsets.u32(4); i++) {
    if (run + 1 < chunks.u32(4) && chunks.u32(8 + 12 * (run + 1)) == i + 1) {
      run++;
    }
    final per = chunks.u32(12 + 12 * run);
    if (per == 0 || per + out.length > count) return const [];
    var pos = wide != null
        ? wide.data.getUint64(8 + 8 * i)
        : offsets.u32(8 + 4 * i);
    for (int j = 0; j < per; j++) {
      final size = sizes.u32(4) == 0
          ? sizes.u32(12 + 4 * out.length)
          : sizes.u32(4);
      if (size < 2 ||
          size > 65536 ||
          !media.any((m) => pos >= m.$1 && pos <= m.$2 - size)) {
        return const [];
      }
      file.setPositionSync(pos);
      final length = ByteData.sublistView(file.readSync(2)).getUint16(0);
      if (length > size - 2 || length > 2048) return const [];
      out.add(AudioChapter(starts[out.length], _title(file.readSync(length))));
      pos += size;
    }
  }
  return out.length == count ? out : const [];
}
