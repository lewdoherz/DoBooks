import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:audiosubs_reader/notebook_page.dart';
import 'package:audiosubs_reader/playback_session.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';
import 'player_library_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'Save from Discover and preview the same and a different book from the mini-player',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('mini-'),
      ))!;
      addTearDown(() => temp.delete(recursive: true));
      final look = (await tester.runAsync(
        () => AppearanceController.load(File('${temp.path}/prefs')),
      ))!;
      addTearDown(look.dispose);
      final library = PlayerLibrary(
        (await tester.runAsync(
          () => Directory('${temp.path}/books').create(),
        ))!,
      );
      await tester.runAsync(() async {
        await File('${library.root.path}/book.json').writeAsString('{}');
        await PlayerLibrary(library.root).savePosition(
          'first',
          ReadingProgress(
            positionMs: 8500,
            pausedAtMs: DateTime.now()
                .subtract(const Duration(minutes: 3))
                .millisecondsSinceEpoch,
          ),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryScreen(library: library, appearance: look),
        ),
      );
      Future<void> tick([int n = 16]) async {
        for (var i = 0; i < n; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump(const Duration(milliseconds: 40));
        }
      }

      Finder control(String name) => find.descendant(
        of: find.byType(MiniPlayer),
        matching: find.byTooltip(name),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder.first);
        await tick();
      }

      await tick(36);
      await tap(find.text('Read & Listen'));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(nativePosition, 8500);
      final first = events;
      await tap(find.byTooltip('Back'));
      expect(find.byType(MiniPlayer), findsOneWidget);

      Future<void> discover() async {
        await tap(find.text('Discover'));
        await tick();
        expect(find.byType(NotebookPage), findsOneWidget);
        expect(find.byType(MiniPlayer), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'Hello');
        await tick(12);
        expect(find.byTooltip('Listen to match'), findsNWidgets(2));
      }

      await discover();
      await tap(find.text('Book first'));
      await tap(find.byTooltip('Save highlight'));
      await tap(find.text('Violet'));
      await tick();
      await tap(find.text('Notebook').last);
      expect(find.text('1 saved  ·  1 of 2 books'), findsOneWidget);
      expect(find.text('Highlight'), findsOneWidget);
      expect(nativePosition, 8500);
      expect(events, first);
      await tap(find.text('Highlight'));
      await tap(find.text('Listen'));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(events, first);
      expect(nativePosition, 0);
      await tap(find.text('Return · 0:08'));
      expect(nativePosition, 8500);
      await tap(find.byTooltip('Back'));
      await discover();
      await tap(find.byTooltip('Listen to match').last);
      await tick();
      expect(events, isNot(first));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(
        tester.widget<ReaderScreen>(find.byType(ReaderScreen)).book.id,
        'second',
      );
      expect(find.text('Return · 0:00'), findsOneWidget);
      expect(
        (await tester.runAsync(
          () => PlayerLibrary(library.root).savedPosition('first'),
        ))?.positionMs,
        8500,
      );
      await tap(find.text('Return · 0:00'));
      await tap(find.byTooltip('Back'));
      await tap(control('Close book'));
      await tap(find.text('Discover'));
      await tick();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'Hello',
      );
      expect(find.byTooltip('Listen to match'), findsNWidgets(2));
      await tap(find.text('Shelf'));
      expect(find.byType(ReaderScreen, skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tick(3);
    },
  );
}
