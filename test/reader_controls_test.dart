import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'Chapter search, text-only browsing, precise playback and stopping at a chapter boundary',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('chapter-ui-'),
      ))!;
      final appearance = (await tester.runAsync(
        () => AppearanceController.load(
          File('${directory.path}/appearance.json'),
        ),
      ))!;
      final book = chaptersFixture(directory: directory.path);
      final passages = (await tester.runAsync(() async {
        await File('${directory.path}/book.json').writeAsString('{}');
        return PassageStore.open(
          BookLibrary(Directory('${directory.path}/books')),
          book,
          null,
        );
      }))!;
      final saved = <ReadingProgress>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: book,
              passages: passages,
              progress: const ReadingProgress(positionMs: 3000),
              appearance: appearance,
              onProgress: (p) async {
                saved.add(p);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Chapter 2 of 6  ·  0:08 left'), findsOneWidget);
        Future<void> settleSave(bool Function() done) async {
          for (var i = 0; i < 100 && !done(); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(done(), isTrue);
        }

        await tester.tap(find.byTooltip('Saved passages'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Bookmark at'));
        await tester.pumpAndSettle();
        await settleSave(() => passages.entries.isNotEmpty);
        expect(passages.entries.single.value.ms, 3000);
        await tester.tap(find.byTooltip('Passage options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add note'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), 'Listen again');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        await settleSave(
          () => passages.entries.single.value.note == 'Listen again',
        );
        expect(find.text('Listen again'), findsOneWidget);
        await tester.tap(find.text('Listen again'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Next chapter'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Resume following'), findsOneWidget);
        expect(nativePosition, 3000);
        await tester.tap(find.byTooltip('Chapters'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'open road');
        await tester.pumpAndSettle();
        await tester.tap(find.text('The open road').last);
        await tester.pumpAndSettle();
        expect(saved.last.track, 1);
        expect(saved.last.positionMs, 1000);
        await tester.tap(find.byTooltip('Playback speed'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Faster'));
        await tester.tap(find.text('Apply speed'));
        await tester.pumpAndSettle();
        expect(saved.last.speed, 1.05);
        await tester.tap(find.byTooltip('Timeline mode'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Current chapter'));
        await tester.pumpAndSettle();
        expect(tester.widget<Slider>(find.byType(Slider)).max, 6000);
        final bar = tester.widget<Slider>(find.byType(Slider));
        bar.onChanged!(2100);
        await tester.pump();
        expect(nativePosition, 1000);
        bar.onChangeEnd!(2100);
        await tester.pumpAndSettle();
        expect(nativePosition, 3100);
        await tester.tap(find.byTooltip('Sleep timer'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('End of this chapter'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Play'));
        await tester.pump();
        expect(find.byIcon(Icons.pause), findsOneWidget);
        nativePosition = 7100;
        // The desktop adapter polls the decoder on each animation frame.
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        expect(saved.last.positionMs, 7000);
        expect(find.byTooltip('Play'), findsOneWidget);
        expect(find.textContaining('Paused at the end'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        for (var retry = 0; retry < 8; retry++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.runAsync(() async {
          await passages.close();
          await appearance.flush();
          appearance.dispose();
          await directory.delete(recursive: true);
        });
      }
    },
  );
}
