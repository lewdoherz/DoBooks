import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/listening_panel.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();

  testWidgets('the shelf can open statistics without a current book', (
    tester,
  ) async {
    final log = ListeningLog(Directory('books'));
    await tester.pumpWidget(
      MaterialApp(
        home: ListeningPage(log: log, books: const []),
      ),
    );
    expect(find.text('LAST 7 DAYS'), findsOneWidget);
    expect(find.text('This book'), findsNothing);
    expect(
      find.text('Play a book to start recording listening time.'),
      findsOneWidget,
    );
  });
  testWidgets('phone and desktop share the player, timer and local history', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('listening-ui-'),
    ))!;
    final look = (await tester.runAsync(
      () => AppearanceController.load(File('${dir.path}/appearance.json')),
    ))!;
    final log = ListeningLog(Directory('${dir.path}/books'));
    final book = chaptersFixture(directory: dir.path);
    await tester.runAsync(log.load);
    final saved = <ReadingProgress>[];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            book: book,
            appearance: look,
            listening: log,
            progress: const ReadingProgress(positionMs: 3000),
            onProgress: (p) async {
              saved.add(p);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('More reader options'));
      await tap(find.text('Now listening'));
      expect(find.byTooltip('Return to reader'), findsOneWidget);
      await tap(find.text('Sleep timer'));
      for (final input in ['0', '181']) {
        await tester.enterText(find.byType(TextField), input);
        await tap(find.text('Set timer'));
        expect(find.text('Use 1 to 180 minutes'), findsOneWidget);
      }
      await tester.enterText(find.byType(TextField), '1');
      await tap(find.text('Set timer'));
      final timeLabel = find.textContaining(RegExp(r'\d:\d\d left'));
      await tap(timeLabel);
      await tap(find.text('+5 min'));
      expect(find.textContaining(RegExp(r'0(5|6):\d\d left')), findsOneWidget);
      await tap(timeLabel);
      await tap(find.text('Cancel timer'));
      expect(nativePosition, 3000);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Return to reader'), findsNothing);
      tester.view.physicalSize = const Size(1100, 760);
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Now listening'));
      await tap(find.byTooltip('Listening statistics'));
      // The log finishes file I/O outside the fake animation clock.
      for (
        var i = 0;
        i < 12 && find.text('LAST 7 DAYS').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pumpAndSettle();
      }
      await tester.pumpAndSettle();
      expect(find.text('LAST 7 DAYS'), findsOneWidget);
      expect(find.text('This book'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(find.text('Sleep timer'));
      await tap(find.text('End of this recording'));
      await tap(find.byTooltip('Play'));
      expect(find.byTooltip('Pause'), findsOneWidget);
      nativePosition = 10000;
      await emit('audio.onComplete', true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump();
      expect(saved.last.track, 1);
      expect(saved.last.positionMs, 0);
      expect(find.byTooltip('Play'), findsOneWidget);
      expect(find.text('Paused at the end of the recording.'), findsOneWidget);
      await tap(find.byTooltip('Return to reader'));
      expect(find.byTooltip('Now listening'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await log.flush();
        await look.flush();
        look.dispose();
        await dir.delete(recursive: true);
      });
    }
  });
}
