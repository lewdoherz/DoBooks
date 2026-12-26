import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/chapter_pages.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'Read, resize, move between chapters, then explicitly seek from the ebook',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('reader-mode-'),
      ))!;
      final prefs = File('${dir.path}/appearance.json');
      final appearance = (await tester.runAsync(() async {
        await prefs.writeAsString(
          jsonEncode(
            const ReaderPreferences(
              readerMode: ReaderMode.read,
              readLayout: PageLayout.spread,
            ).toJson(),
          ),
        );
        return AppearanceController.load(prefs);
      }))!;
      final book = chaptersFixture(directory: dir.path);
      book.blocks[1] = BookBlock(
        id: 'p1',
        chapter: 'River bank',
        kind: 'p',
        runs: [BookRun(text: 'The boat slipped down the river. ' * 90)],
      );
      final saved = <TextPlace>[];
      final audio = <ReadingProgress>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 810);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      Future<void> open(TextPlace start) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: book,
              progress: const ReadingProgress(positionMs: 3000),
              initialTextPlace: start,
              appearance: appearance,
              onTextPlace: (p) async {
                saved.add(p);
              },
              onProgress: (p) async {
                audio.add(p);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      try {
        await open(const TextPlace(1, 20));
        expect(find.byType(ChapterPages), findsOneWidget);
        expect(find.textContaining('Page 1 of '), findsOneWidget);
        await tap(find.byTooltip('Next page'));
        final place = saved.single;
        expect(place.block, 1);
        expect(place.offset, greaterThan(20));
        tester.view.physicalSize = const Size(1100, 810);
        await tester.pumpAndSettle();
        expect(find.textContaining('Pages '), findsOneWidget);
        expect(saved.single, place);
        expect(
          tester.widget<ChapterPages>(find.byType(ChapterPages)).place,
          place,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await open(place);
        expect(
          tester.widget<ChapterPages>(find.byType(ChapterPages)).place,
          place,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
        expect(saved.last.offset, greaterThan(place.offset));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(saved.last.block, 4);
        expect(audio, isEmpty);
        expect(nativePosition, 3000);
        await tap(find.byTooltip('Listen from here'));
        expect(audio.last.track, 1);
        expect(audio.last.positionMs, 1000);
        expect(appearance.value.readerMode, ReaderMode.combined);
        expect(find.byType(ChapterPages), findsNothing);
        final count = saved.length;
        await tap(find.byTooltip('Reading mode'));
        await tap(find.text('Pages'));
        await tap(find.text('Apply'));
        expect(find.byType(ChapterPages), findsOneWidget);
        await tap(find.byTooltip('Previous page'));
        expect(saved, hasLength(count));
        expect(audio.last.positionMs, 1000);
        expect(find.byTooltip('Resume following'), findsOneWidget);
        await tap(find.byTooltip('Reading mode'));
        await tap(find.text('Read'));
        await tap(find.text('Scroll'));
        await tap(find.text('Apply'));
        expect(appearance.value.readLayout, PageLayout.scroll);
        expect(find.byTooltip('Listen from here'), findsOneWidget);
        final time = audio.last.positionMs;
        await tester.drag(
          find.byKey(const ValueKey('reader-page')),
          const Offset(0, 510),
        );
        await tester.pumpAndSettle();
        expect(audio.last.positionMs, time);
        await tap(find.byTooltip('Reading mode'));
        await tap(find.text('Listen'));
        await tap(find.text('Apply'));
        expect(find.text('Now listening'), findsOneWidget);
        expect(audio.last.positionMs, time);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.runAsync(() => dir.delete(recursive: true));
        appearance.dispose();
      }
    },
  );
}
