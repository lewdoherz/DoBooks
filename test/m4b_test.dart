import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/m4b.dart';
import 'package:audiosubs_reader/reading_index.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> u32(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();
List<int> atom(String name, List<int> data) => [
  ...u32(8 + data.length),
  ...name.codeUnits,
  ...data,
];

void main() {
  late Directory root;
  late File audio;
  setUp(() {
    root = Directory.systemTemp.createTempSync('chapter-table');
    audio = File('${root.path}/test.m4b');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'Nero chapters survive index encoding and track-local lookups',
    () async {
      final records = <int>[1, 0, 0, 0, 0, 0, 0, 0, 2];
      for (final (i, title) in ['Départ', '到着'].indexed) {
        final name = utf8.encode(title);
        records.addAll([...u32(0), ...u32(i * 15000000), name.length, ...name]);
      }
      audio.writeAsBytesSync(atom('moov', atom('udta', atom('chpl', records))));
      final marks = readM4bChapters(audio, 4000);
      expect(marks.map((c) => c.startMs), [0, 1500]);
      final book = ReaderBook(
        id: 'recording',
        title: 'Journey',
        author: 'T',
        directory: '',
        alignment: {},
        blocks: [],
        cues: [],
        tracks: [
          AudioTrack(
            path: 'a.m4a',
            title: 'Audio',
            durationMs: 4000,
            chapters: marks,
          ),
        ],
      );
      final index = await ReadingIndex.decode(ReadingIndex.encode(book)!, '');
      expect(index.tracks.single.titleAt(1499), 'Départ');
      expect(index.tracks.single.titleAt(1500), '到着');
      expect(readM4bChapters(audio, 1000), isEmpty);
      expect(
        () => AudioChapter.parse([
          marks.last.toJson(),
          marks.first.toJson(),
        ], 4000),
        throwsFormatException,
      );
    },
  );
  test(
    'QuickTime text sample table honors track reference and chunk bounds',
    () {
      final samples = [0, 3, ...'One'.codeUnits, 0, 3, ...'Two'.codeUnits];
      final table = [
        ...atom('stts', [...u32(0), ...u32(1), ...u32(2), ...u32(2000)]),
        ...atom('stsz', [...u32(0), ...u32(5), ...u32(2)]),
        ...atom('stsc', [
          ...u32(0),
          ...u32(1),
          ...u32(1),
          ...u32(2),
          ...u32(1),
        ]),
        ...atom('stco', [...u32(0), ...u32(1), ...u32(8)]),
      ];
      final media = [
        ...atom('mdhd', [...List.filled(12, 0), ...u32(1000)]),
        ...atom('hdlr', [...List.filled(8, 0), ...'text'.codeUnits]),
        ...atom('minf', atom('stbl', table)),
      ];
      final bytes = [
        ...atom('mdat', samples),
        ...atom('moov', [
          ...atom('trak', [
            ...atom('tkhd', [...List.filled(12, 0), ...u32(1)]),
            ...atom('tref', atom('chap', u32(2))),
          ]),
          ...atom('trak', [
            ...atom('tkhd', [...List.filled(12, 0), ...u32(2)]),
            ...atom('mdia', media),
          ]),
        ]),
      ];
      audio.writeAsBytesSync(bytes);
      expect(readM4bChapters(audio, 4000).last.title, 'Two');
      bytes[8] = 255;
      audio.writeAsBytesSync(bytes);
      expect(readM4bChapters(audio, 4000), isEmpty);
      audio.writeAsBytesSync([0, 0, 0, 1, ...'moov'.codeUnits, 255, 255]);
      expect(readM4bChapters(audio, 4000), isEmpty);
    },
  );
  test('Letter spacing persists and older settings remain normal', () {
    const original = ReaderPreferences();
    final wide = original.copyWith(letterSpacing: LetterSpacing.wide);
    expect(
      ReaderPreferences.fromJson(wide.toJson()).letterSpacing,
      LetterSpacing.wide,
    );
    expect(
      ReaderPreferences.fromJson(original.toJson()..remove('letterSpacing'))
          .letterSpacing,
      LetterSpacing.normal,
    );
  });
}
