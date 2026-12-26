import 'dart:async';
import 'dart:io';

import 'package:audiosubs_reader/activity_panel.dart';
import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/chapter_pages.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  test('Monotonic reading clock caps idle time, discards background intervals and resumes on interaction', () {
    final clock = ReadingMeter();
    expect(clock.tick(100, visible: true), 0);
    expect(clock.tick(15100, visible: true), 15000);
    expect(clock.tick(200100, visible: true), 105000);
    expect(clock.tick(235100, visible: true, interaction: true), 0);
    expect(clock.tick(245100, visible: false), 10000);
    expect(clock.tick(455100, visible: false), 0);
    expect(clock.tick(458100, visible: true), 0);
    expect(clock.tick(463100, visible: true), 5000);
    expect(clock.session, 135000);
  });

  test('Daily combined time, pace, habits and preferred mode survive midnight and restart', () async {
    final dir = await Directory.systemTemp.createTemp('activity-');
    addTearDown(() => dir.delete(recursive: true));
    final books = Directory('${dir.path}/books');
    final log = ListeningLog(books);
    await log.load();
    final id = listeningKey('test');
    final end = DateTime(2026, 2, 1, 0, 0, 10);
    final before = DateTime(2026, 1, 31, 23, 59);
    log.addReading(id, 60000, end);
    log.add(id, 30000, before);
    log.addReading(id, 20000, before, along: true);
    expect(log.recordPace(id, 12000, 30000, before), isFalse);
    expect(log.recordPace(id, 120, 35000, before), isTrue);
    expect(log.recordPace(id, 120, 35000, before), isFalse);
    expect(log.recordPace(id, -30, 5000, before), isFalse);
    await log.setSummaries(true);
    await log.remember('test', ReaderMode.read, time: end);
    await log.setTarget(ActivityKind.reading, 15);
    await log.setTarget(ActivityKind.combined, 20);
    final fresh = ListeningLog(books);
    await fresh.load();
    expect(fresh.summaries, isTrue);
    expect(fresh.recent('test')!.mode, ReaderMode.read);
    expect(fresh.target(ActivityKind.reading), 15);
    expect(fresh.target(ActivityKind.combined), 20);
    expect(fresh.goal, 0);
    expect(fresh.activityDay(before, ActivityKind.combined), 80000);
    expect(fresh.activityDay(before, ActivityKind.reading), 70000);
    expect(fresh.activityDay(end, ActivityKind.combined), 10000);
    expect(fresh.activity(first: end).text.reading, 10000);
    expect(fresh.activity(last: before).text.reading, 70000);
    expect(fresh.activityStreak(end, ActivityKind.reading), 2);
    expect(fresh.activity().wpm, 206);
    expect(fresh.activityByBook(ActivityKind.combined)[id], 90000);
    expect(fresh.activityByBook(ActivityKind.reading)[id], 80000);
    expect(fresh.activityByBook(ActivityKind.listening)[id], 30000);
    expect(() => ReadingDay.parse([0, 0, 999999, 1]), throwsFormatException);
  });

  testWidgets(
    'A paired ebook offers a live handoff, preserves audio and ignores a response after a local turn',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('handoff-text-'),
      ))!;
      final appearance = (await tester.runAsync(
        () => AppearanceController.load(File('${dir.path}/prefs')),
      ))!;
      final book = chaptersFixture(directory: dir.path);
      final log = ListeningLog(Directory('${dir.path}/books'));
      await tester.runAsync(log.load);
      final written = <TextPlace>[],
          adopted = <TextPlace>[],
          audio = <ReadingProgress>[];
      final slow = Completer<VersionedPlan?>();
      var version = 1;
      var rating = -1;
      Future<VersionedPlan?> probe() async {
        if (version == 3) return slow.future;
        return VersionedPlan(
          version,
          ReadingPlan(textPlace: TextPlace(version == 1 ? 4 : 1, 0)),
          textDevice: 'Tablet',
          textSavedAt: DateTime.now().millisecondsSinceEpoch,
        );
      }

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 834);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Future<void> poll() async {
        await tester.pump(const Duration(seconds: 16));
        await tester.pumpAndSettle();
      }

      TextPlace current() =>
          tester.widget<ChapterPages>(find.byType(ChapterPages)).place;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: book,
              progress: const ReadingProgress(positionMs: 3000),
              onProgress: (p) async {
                audio.add(p);
              },
              initialMode: ReaderMode.read,
              initialTextPlace: const TextPlace(0, 0),
              appearance: appearance,
              onTextPlace: (p) async {
                written.add(p);
              },
              adoptText: adopted.add,
              checkText: probe,
              listening: log,
              onReadFinished: (stars) async {
                rating = stars;
                return null;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await poll();
        expect(find.text('Continue from Tablet?'), findsOneWidget);
        expect(current().block, 0);
        await tap(find.text('Continue'));
        expect(current().block, 4);
        expect(adopted.single.block, 4);
        expect(written, isEmpty);
        version = 2;
        await poll();
        await tap(find.byTooltip('Keep this place'));
        expect(written.single.block, 4);
        expect(current().block, 4);
        version = 3;
        await poll();
        await tap(find.byTooltip('Next page'));
        final local = current();
        slow.complete(
          const VersionedPlan(3, ReadingPlan(textPlace: TextPlace(2, 0))),
        );
        await tester.pumpAndSettle();
        expect(current(), local);
        expect(find.textContaining('Continue from'), findsNothing);
        expect(audio, isEmpty);
        await tap(find.byTooltip('Next page'));
        await tap(find.byTooltip('Finish book'));
        await tap(find.byTooltip('4 stars'));
        await tap(find.text('Mark as finished'));
        expect(rating, 4);
        expect(audio, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.runAsync(() => dir.delete(recursive: true));
        appearance.dispose();
      }
    },
  );

  testWidgets(
    'Activity is legible at shelf and desk widths and separates goals',
    (tester) async {
      final log = ListeningLog(Directory('test-activity/books'));
      final item = ShelfItem(local: chaptersFixture());
      final now = DateTime.now();
      log.add(listeningKey(item.id), 60000, now);
      log.addReading(listeningKey(item.id), 90000, now);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final width in [320.0, 390.0, 1150.0]) {
        tester.view.physicalSize = Size(width, 850);
        await tester.pumpWidget(
          MaterialApp(
            home: ActivityPage(log: log, books: [item]),
          ),
        );
        await tester.pumpAndSettle();
        for (final kind in ['Reading', 'Listening', 'Combined']) {
          await tester.tap(find.text(kind).first);
          await tester.pumpAndSettle();
          expect(
            find.byTooltip('Set ${kind.toLowerCase()} goal'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );
}
