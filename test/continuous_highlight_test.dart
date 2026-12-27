import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';

const text = 'Light falls, birds sing. Night comes.';
ReaderBook sample() {
  BookCue word(
    String value,
    int a,
    int b, {
    int track = 0,
    String block = 'a',
  }) => BookCue(
    track: track,
    startMs: a,
    endMs: b,
    blockId: block,
    start: text.indexOf(value),
    end: text.indexOf(value) + value.length,
  );
  return ReaderBook(
    id: 'pause',
    title: 'Light',
    author: 'Test',
    directory: '.',
    blocks: [
      for (final id in ['a', 'b'])
        BookBlock(
          id: id,
          chapter: 'One',
          kind: 'p',
          runs: const [
            BookRun(text: 'Light '),
            BookRun(text: 'falls', italic: true),
            BookRun(text: ', birds sing. Night comes.'),
          ],
        ),
    ],
    tracks: const [
      AudioTrack(path: 'one.wav', title: 'Morning', durationMs: 10000),
      AudioTrack(path: 'two.wav', title: 'Night', durationMs: 10000),
    ],
    cues: [
      word('Light', 100, 300),
      word('falls', 800, 1100),
      word('birds', 1600, 1900),
      word('sing', 2200, 2460),
      word('Night', 3200, 3450),
      word('comes', 4000, 4350),
      word('Light', 5200, 5300, block: 'b'),
      word('falls', 30, 220, block: 'b', track: 1),
    ],
    alignment: const {},
  );
}

void main() {
  setUpReaderAudio();
  const sentence = HighlightRangeMode.sentence,
      phrase = HighlightRangeMode.phrase;
  test('interior silence keeps its group but never becomes a spoken word', () {
    final b = sample();
    final h = NarrationHighlight(b, {'a': 0, 'b': 1});
    for (final ms in [300, 301, 450, 799, 300]) {
      expect(b.cueAt(0, ms), isNull);
      expect(h.at(0, ms, HighlightRangeMode.word), isNull);
      expect(h.at(0, ms, phrase), b.cues.first);
      expect(h.at(0, ms, sentence), b.cues.first);
    }
    expect(h.at(0, 800, phrase), b.cues[1]);
    for (final ms in [1100, 1250, 1599]) {
      expect(h.at(0, ms, phrase), isNull);
      expect(h.at(0, ms, sentence), b.cues[1]);
      expect(h.at(0, ms, phrase), isNull);
    }
  });
  test('seeks, punctuation, paragraph breaks and track boundaries clear stale highlights', () {
    final b = sample();
    final h = NarrationHighlight(b, {'a': 0, 'b': 1});
    for (final mode in [sentence, phrase]) {
      expect(h.at(0, 99, mode), isNull);
      expect(h.at(0, 2100, mode), b.cues[2]);
      expect(h.at(0, 2460, mode), isNull);
      expect(h.at(0, 3199, mode), isNull);
      expect(h.at(0, 3200, mode), b.cues[4]);
      expect(h.at(0, 5000, mode), isNull);
      expect(h.at(0, 7000, mode), isNull);
      expect(h.at(1, 29, mode), isNull);
      expect(h.at(1, 30, mode), b.cues.last);
      expect(h.at(1, 220, mode), isNull);
      expect(h.at(0, 500, mode), b.cues[0]);
    }
  });
  testWidgets(
    'reader keeps the painted range on every tick, including when opening mid-pause',
    (t) async {
      final dir = (await t.runAsync(
        () => Directory.systemTemp.createTemp('pause-test-'),
      ))!;
      final prefs = (await t.runAsync(
        () => AppearanceController.load(File('${dir.path}/prefs.json')),
      ))!;
      Future<void> use(
        HighlightRangeMode mode, {
        PageLayout layout = PageLayout.scroll,
      }) async {
        await t.runAsync(
          () => prefs.update(
            prefs.value.copyWith(
              highlightRange: mode,
              combinedLayout: layout,
              boldHighlight: true,
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      String? shown() {
        final ranges = t
            .widgetList<ReadingMarker>(find.byType(ReadingMarker))
            .map((m) => m.range)
            .where((r) => r.isValid && !r.isCollapsed);
        return ranges.isEmpty ? null : ranges.first.textInside(text);
      }

      Future<void> tick(int ms, String? expected) async {
        nativePosition = ms;
        await t.pump(const Duration(milliseconds: 55));
        await t.pump();
        expect(shown(), expected, reason: 'Expected at $ms ms');
      }

      try {
        await use(phrase);
        await t.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: sample(),
              progress: const ReadingProgress(positionMs: 425),
              appearance: prefs,
              onProgress: (_) async {},
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(shown(), 'Light falls,');
        await use(HighlightRangeMode.word);
        expect(shown(), isNull);
        await use(sentence);
        const first = 'Light falls, birds sing.';
        expect(shown(), first);
        await t.tap(find.byIcon(Icons.play_arrow));
        await t.pump();
        for (int ms = 450; ms <= 2450; ms += 50) {
          await tick(ms, first);
        }
        await tick(2460, null);
        await tick(3320, 'Night comes.');
        await tick(3720, 'Night comes.');
        await tick(1350, first);
        await use(phrase);
        expect(shown(), isNull);
        await tick(1620, 'birds sing.');
        await tick(2020, 'birds sing.');
        await use(sentence, layout: PageLayout.pages);
        await tick(1750, first);
        await tick(2100, first);
        await tick(2800, null);
        await tick(3500, 'Night comes.');
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.pump();
        await t.runAsync(() => dir.delete(recursive: true));
      }
    },
  );
}
