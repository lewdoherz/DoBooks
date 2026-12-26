import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:audiosubs_reader/playback_session.dart';
import 'package:audiosubs_reader/plan_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';
import 'player_library_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'playing consumes a queued book and autoplay preserves the mini-player',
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

      Future<void> tap(Finder finder) async {
        await tester.tap(finder.first);
        await tick();
      }

      await tick(36);
      await tap(find.byTooltip('Reading status'));
      await tap(find.text('Want to read'));
      await tap(find.byTooltip('4 of 5 stars'));
      await tap(find.text('Save reading status'));
      expect(find.text('Want to read'), findsOneWidget);
      await tap(find.byTooltip('Open Up Next'));
      await tap(find.text('Autoplay next book'));
      expect(look.value.autoplayNext, isTrue);
      await tap(find.byTooltip('Add to Up Next').last);
      await tap(find.byTooltip('Back'));
      expect(find.text('Manage'), findsOneWidget);
      await tap(find.text('Read & Listen'));
      await tap(find.byTooltip('Play'));
      await tap(find.byTooltip('Back'));
      expect(find.byTooltip('Pause'), findsOneWidget);
      final initial = events;
      nativePosition = 10000;
      await emit('audio.onComplete', true);
      await tick(45);
      expect(events, isNot(initial));
      expect(find.byType(MiniPlayer), findsOneWidget);
      expect(find.byTooltip('Pause'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MiniPlayer),
          matching: find.text('Book second'),
        ),
        findsOneWidget,
      );
      expect(find.text('Manage'), findsNothing);
      await tap(find.byTooltip('Close book'));
      final plans = await tester.runAsync(
        () => PlanStore(library).capture(100000),
      );
      expect(
        plans!.values.singleWhere((p) => p.rating == 4).completions,
        hasLength(1),
      );
      expect(plans.values.every((p) => p.rank == null), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tick(3);
    },
  );
}
