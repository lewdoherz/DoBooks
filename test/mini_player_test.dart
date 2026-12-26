import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_page.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:audiosubs_reader/playback_session.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/smart_resume.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';
import 'server_fixtures.dart';

class _Library extends BookLibrary {
  _Library(super.root);
  @override
  Future<List<ReaderBook>> books() async => [
    for (final name in ['first', 'second'])
      ReaderBook.fromJson(
        serverManifest(id: name, title: 'Book $name')
          ..['tracks'][0]['durationMs'] = 10000,
        root.path,
      ),
  ];
  @override
  Future<String?> mostRecent(List<ReaderBook> books) async => 'first';
}

void main() {
  setUpReaderAudio();
  test(
    'resume gives a bounded, chapter-safe lead-in only after a long pause',
    () {
      int resume(int seconds, {int? cue, int start = 0}) => resumePosition(
        positionMs: 30000,
        pause: Duration(seconds: seconds),
        sentenceMs: cue,
        chapterStartMs: start,
      );
      expect(resume(29, cue: 24000), 30000);
      expect(resume(30, cue: 20000), 20000);
      expect(resume(32, cue: 19999), 25000);
      expect(resume(60, start: 29800, cue: 27000), 29800);
      expect(resume(-60), 30000);
      expect(resume(120), 25000);
      expect(
        ReaderPreferences.fromJson(const {'schemaVersion': 1}).smartResume,
        isTrue,
      );
      final off = const ReaderPreferences().copyWith(smartResume: false);
      expect(ReaderPreferences.fromJson(off.toJson()).smartResume, isFalse);
    },
  );

  testWidgets('one player across shelf, details, reader and book switches', (
    tester,
  ) async {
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
    final library = _Library(
      (await tester.runAsync(() => Directory('${temp.path}/books').create()))!,
    );
    await tester.runAsync(() async {
      await File('${library.root.path}/book.json').writeAsString('{}');
      await _Library(library.root).savePosition(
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
    await tap(find.text('Resume'));
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(nativePosition, 8500);
    final first = events;
    await tap(find.byTooltip('Back'));
    expect(find.byType(MiniPlayer), findsOneWidget);
    await tap(control('Play'));
    expect(nativePosition, lessThan(8500));
    expect(control('Pause'), findsOneWidget);
    await tap(find.text('Details'));
    expect(find.byType(BookPage), findsOneWidget);
    await tap(control('Pause'));
    final paused = nativePosition;
    await tap(control('Play'));
    expect(nativePosition, paused);
    await tap(
      find.descendant(
        of: find.byType(MiniPlayer),
        matching: find.text('Book first'),
      ),
    );
    expect(events, first);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await tap(find.byTooltip('Back'));
    tester.view.physicalSize = const Size(1100, 810);
    await tick();
    expect(find.text('Reading desk'), findsOneWidget);
    await tap(control('Pause'));
    await tap(control('Back 15 seconds'));
    expect(nativePosition, 0);
    expect(events, first);
    await tap(find.text('Book second'));
    await tap(find.text('Read'));
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(events, isNot(first));
    await tap(find.byTooltip('Back'));
    await tap(control('Close book'));
    expect(find.byType(ReaderScreen, skipOffstage: false), findsNothing);
    expect(find.byType(MiniPlayer), findsNothing);
    expect(
      (await tester.runAsync(
        () => _Library(library.root).savedPosition('first'),
      ))?.positionMs,
      0,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tick(3);
  });
}
