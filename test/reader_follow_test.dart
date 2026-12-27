import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'continuous_highlight_test.dart' show sample;
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'a long paragraph glides into view and manual browsing suspends following',
    (t) async {
      final prefs = (await t.runAsync(
        () => AppearanceController.load(
          File(
            '${Directory.systemTemp.path}/no-following-prefs-${DateTime.now().microsecondsSinceEpoch}',
          ),
        ),
      ))!;
      addTearDown(prefs.dispose);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const line = 'Along the river.\n';
      final book = ReaderBook(
        id: 'long',
        title: 'Long',
        author: '',
        directory: '.',
        blocks: [
          BookBlock(
            id: 'b',
            kind: 'p',
            chapter: 'One',
            runs: [BookRun(text: line * 60)],
          ),
        ],
        tracks: sample().tracks,
        cues: [
          for (int n = 0; n < 60; n++)
            BookCue(
              track: 0,
              startMs: n * 160,
              endMs: n * 160 + 150,
              blockId: 'b',
              start: n * line.length,
              end: n * line.length + 5,
            ),
        ],
        alignment: const {},
      );
      await t.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            book: book,
            progress: const ReadingProgress(positionMs: 10),
            autoplay: true,
            appearance: prefs,
            onProgress: (_) async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.pause), findsOneWidget);
      final marker = find.byType(ReadingMarker).first;
      double y() => t.getTopLeft(marker).dy;
      final initial = y();
      nativePosition = 14 * 160 + 10;
      await t.pump(const Duration(milliseconds: 65));
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      final moving = y();
      await t.pump(const Duration(milliseconds: 260));
      expect(moving, lessThan(initial));
      expect(y(), lessThan(moving));
      await t.drag(find.byType(SelectionArea), const Offset(0, -120));
      for (var frame = 0; frame < 12; frame++) {
        await t.pump(const Duration(milliseconds: 80));
      }
      expect(find.byTooltip('Resume following'), findsOneWidget);
      final manual = y();
      nativePosition = 35 * 160 + 10;
      await t.pump(const Duration(milliseconds: 75));
      for (var frame = 0; frame < 12; frame++) {
        await t.pump(const Duration(milliseconds: 80));
      }
      expect(y(), closeTo(manual, .5));
      await t.tap(find.byTooltip('Resume following'));
      for (var frame = 0; frame < 12; frame++) {
        await t.pump(const Duration(milliseconds: 80));
      }
      expect(y(), lessThan(manual));
      await t.tap(find.byIcon(Icons.pause));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
}
