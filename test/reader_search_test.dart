import 'dart:io';

import 'package:audiosubs_reader/annotations.dart';
import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'Preview, repeat, keep and return across recordings, phone and desk',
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
              switchBook: (_) {},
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
        Future<void> search(
          String value, {
          bool play = false,
          bool rail = false,
        }) async {
          if (!rail) {
            await tester.tap(find.byTooltip('Find in book'));
            await tester.pumpAndSettle();
          }
          await tester.enterText(find.byType(TextField), value);
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pumpAndSettle();
          final first = find.byKey(const ValueKey('book-hit-0'));
          expect(first, findsOneWidget);
          if (play) {
            await tester.tap(find.byTooltip('Listen to match 1'));
          } else {
            await tester.tap(first, warnIfMissed: true);
          }
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump();
        }

        await search('page 4');
        expect(nativePosition, 1000);
        expect(saved.last.positionMs, 3000);
        expect(find.text('Return · 0:03'), findsOneWidget);
        expect(find.byTooltip('Play'), findsOneWidget);
        await tester.tap(find.byTooltip('Repeat passage'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        nativePosition = 1820;
        await tester.pump(const Duration(milliseconds: 70));
        await tester.pump(const Duration(milliseconds: 200));
        expect(nativePosition, 1000);
        await tester.tap(find.byTooltip('Stop repeating'));
        await tester.pump(const Duration(seconds: 6));
        expect(
          saved.every((p) => p.track == 0 && p.positionMs == 3000),
          isTrue,
        );
        await tester.tap(find.text('Return · 0:03'));
        await tester.pumpAndSettle();
        expect(nativePosition, 3000);
        expect(find.byTooltip('Play'), findsOneWidget);
        await search('page 3');
        expect(nativePosition, 3000);
        expect(find.text('Text only'), findsOneWidget);
        expect(find.text('Keep here'), findsNothing);
        await search('page 5', play: true);
        expect(nativePosition, 7000);
        expect(find.byTooltip('Pause'), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump(const Duration(seconds: 6));
        expect(
          saved.every((p) => p.track == 0 && p.positionMs == 3000),
          isTrue,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(nativePosition, 3000);
        expect(find.byTooltip('Play'), findsOneWidget);
        await search('page 4');
        await tester.tap(find.text('Keep here'));
        await tester.pumpAndSettle();
        expect(saved.last.track, 1);
        expect(saved.last.positionMs, 1000);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(saved.last.track, 0);
        expect(nativePosition, 3000);
        await tester.tap(find.byTooltip('More reader options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Focus mode'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Exit focus mode'), findsOneWidget);
        await tester.tap(find.byTooltip('Exit focus mode'));
        await tester.pumpAndSettle();
        tester.view.physicalSize = const Size(1120, 760);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await passages.save(
            const Passage(
              track: 1,
              ms: 1400,
              block: 'p4',
              start: 0,
              end: 6,
              note: 'Quiet morning',
            ),
            color: PassageInk.sky,
          );
          await passages.save(const Passage(track: 0, ms: 3900));
        });
        await tester.tap(find.text('Saved'));
        await tester.pumpAndSettle();
        expect(find.text('Quiet morning'), findsOneWidget);
        await tester.tap(find.text('Bookmarks'));
        await tester.pumpAndSettle();
        expect(find.text('Quiet morning'), findsNothing);
        await tester.tap(find.text('Notes'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'MORNING');
        await tester.pumpAndSettle();
        expect(find.text('Quiet morning'), findsOneWidget);
        expect(find.text('Sky'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'absent');
        await tester.pumpAndSettle();
        expect(find.text('No saved passages match.'), findsOneWidget);
        await tester.tap(find.text('Chapters'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await search('Page 5', rail: true);
        expect(nativePosition, 7000);
        await search('page 4', rail: true);
        expect(nativePosition, 1000);
        expect(find.text('Return · 0:03'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(saved.last.track, 0);
        expect(saved.last.positionMs, 3000);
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
