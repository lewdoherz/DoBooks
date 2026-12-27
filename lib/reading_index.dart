import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'book.dart';

/// The canonical manifest stays unchanged for sync and old clients. Store the
/// same UTF-16 offsets and track-local times as a sequence of signed deltas.
/// Only the compact representation travels over the wire. No search terms do.
abstract final class ReadingIndex {
  static const maxBytes = 64 * 1024 * 1024;
  static const _maxCues = 900000;
  static const _bound = 1 << 48;

  static Uint8List? encode(ReaderBook book) {
    if (book.cues.length > _maxCues) return null;
    final ids = {for (final (i, b) in book.blocks.indexed) b.id: i};
    final buffer = BytesBuilder(copy: false);
    final previous = List.filled(6, 0);
    for (final c in book.cues) {
      final row = [
        c.track,
        c.startMs,
        c.endMs - c.startMs,
        ids[c.blockId]!,
        c.start,
        c.end - c.start,
      ];
      for (int i = 0; i < 6; i++) {
        if (row[i].abs() >= _bound) return null;
        final d = row[i] - previous[i];
        previous[i] = row[i];
        var n = d < 0 ? -2 * d - 1 : 2 * d;
        while (n >= 128) {
          buffer.addByte(128 | (n & 127));
          n >>= 7;
        }
        buffer.addByte(n);
      }
    }
    final json = <String, dynamic>{
      'schemaVersion': 1,
      if (book.format != BookFormat.paired) 'format': book.format.name,
      'id': book.id,
      'title': book.title,
      'author': book.author,
      'blocks': [
        for (final b in book.blocks)
          {
            'id': b.id,
            'chapter': b.chapter,
            'kind': b.kind,
            if (b.image != null) 'image': b.image,
            'runs': [
              for (final r in b.runs)
                {
                  'text': r.text,
                  if (r.bold) 'bold': true,
                  if (r.italic) 'italic': true,
                  if (r.underline) 'underline': true,
                  if (r.monospace) 'monospace': true,
                  if (r.strike) 'strike': true,
                },
            ],
          },
      ],
      'tracks': [
        for (final t in book.tracks)
          {
            'path': t.path,
            'title': t.title,
            'durationMs': t.durationMs,
            if (t.chapters.isNotEmpty)
              'chapters': [for (final c in t.chapters) c.toJson()],
          },
      ],
      'alignment': book.alignment,
      'delta1': base64Encode(buffer.takeBytes()),
    };
    final raw = utf8.encode(jsonEncode(json));
    if (raw.length > maxBytes) return null;
    final encoded = gzip.encode(raw);
    return encoded.length <= maxBytes ? Uint8List.fromList(encoded) : null;
  }

  static Future<ReaderBook> decode(
    Uint8List compressed,
    String directory,
  ) async {
    if (compressed.length > maxBytes) {
      throw const FormatException('Index too large');
    }
    final out = BytesBuilder(copy: false);
    // Bound decompression even for a corrupt server response.
    final pieces = Stream<List<int>>.fromIterable([
      for (var i = 0; i < compressed.length; i += 8192)
        Uint8List.sublistView(
          compressed,
          i,
          (i + 8192).clamp(0, compressed.length),
        ),
    ]);
    await for (final chunk in pieces.transform(gzip.decoder)) {
      if (out.length + chunk.length > maxBytes) {
        throw const FormatException('Index too large');
      }
      out.add(chunk);
    }
    final doc = jsonDecode(utf8.decode(out.takeBytes()));
    if (doc is! Map<String, dynamic> ||
        doc['blocks'] is! List ||
        doc['delta1'] is! String) {
      throw const FormatException('Invalid reading index');
    }
    final blocks = doc['blocks'] as List;
    final bytes = base64Decode(doc.remove('delta1'));
    final row = List.filled(6, 0);
    final cues = <BookCue>[];
    int cursor = 0;
    while (cursor < bytes.length) {
      if (cues.length >= _maxCues) {
        throw const FormatException('Too many timings');
      }
      for (int i = 0; i < 6; i++) {
        int n = 0, shift = 0;
        while (true) {
          if (cursor >= bytes.length || shift > 49) {
            throw const FormatException('Invalid timing');
          }
          final b = bytes[cursor++];
          n |= (b & 127) << shift;
          if (b < 128) break;
          shift += 7;
        }
        row[i] += n.isOdd ? -(n >> 1) - 1 : n >> 1;
        if (row[i] < 0 || row[i] >= _bound) {
          throw const FormatException('Invalid timing');
        }
      }
      if (row[3] >= blocks.length ||
          blocks[row[3]] is! Map ||
          blocks[row[3]]['id'] is! String) {
        throw const FormatException('Unknown block');
      }
      cues.add(
        BookCue(
          track: row[0],
          startMs: row[1],
          endMs: row[1] + row[2],
          blockId: blocks[row[3]]['id'],
          start: row[4],
          end: row[4] + row[5],
        ),
      );
    }
    return ReaderBook.fromJson(doc, directory, indexedCues: cues);
  }
}
