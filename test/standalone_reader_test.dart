import 'dart:io';

import 'package:audiosubs_reader/add_books.dart';
import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/standalone.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';
import 'server_fixtures.dart';

void main() {
  setUpReaderAudio();
  testWidgets('Add books and track ordering on a narrow phone', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 620);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => FilledButton(
              onPressed: () => showAddBooks(ctx),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Ebook'), findsOneWidget);
    expect(find.text('Prepared book'), findsOneWidget);
    await tester.tap(find.text('Audiobook'));
    await tester.pumpAndSettle();
    final choices = reviewTracks(tester.element(find.text('Open')), [
      BookInput.drop('10.mp3'),
      BookInput.drop('2.mp3'),
    ]);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('2.mp3')).dy,
      lessThan(tester.getTopLeft(find.text('10.mp3')).dy),
    );
    await tester.tap(find.byTooltip('Move earlier').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add audiobook'));
    await tester.pumpAndSettle();
    expect((await choices)!.first.name, '10.mp3');
  });
  for (final format in [BookFormat.ebook, BookFormat.audiobook]) {
    testWidgets('${format.label} has no unavailable modes on phone or desk', (
      tester,
    ) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('mode-'),
      ))!;
      final look = (await tester.runAsync(
        () => AppearanceController.load(File('${dir.path}/prefs.json')),
      ))!;
      final doc = serverManifest();
      doc['format'] = format.name;
      doc['cues'] = [];
      doc['blocks'] = format.text ? [doc['blocks'].first] : [];
      doc['tracks'] = format.audio
          ? [
              ...doc['tracks'],
              {'path': 'audio/another.mp3', 'title': 'Two', 'durationMs': 6000},
            ]
          : [];
      if (format.audio) {
        doc['tracks'][0]['chapters'] = [
          {'startMs': 0, 'title': 'Opening'},
          {'startMs': 2200, 'title': 'Departure'},
        ];
      }
      final book = ReaderBook.fromJson(doc, dir.path);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        tester.view.physicalSize = const Size(320, 680);
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: book,
              appearance: look,
              progress: const ReadingProgress(),
              onProgress: (p) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final width in [320.0, 1024.0]) {
          tester.view.physicalSize = Size(width, 740);
          await tester.pumpAndSettle();
          if (format.audio) {
            expect(find.text('Now listening'), findsOneWidget);
            expect(find.byTooltip('Return to reader'), findsNothing);
            expect(find.byTooltip('Audio tracks'), findsOneWidget);
          } else {
            expect(find.text('Hello world.', findRichText: true), findsWidgets);
            expect(find.byTooltip('Audio tracks'), findsNothing);
            expect(find.byTooltip('Play'), findsNothing);
          }
          expect(tester.takeException(), isNull);
        }
        if (format.audio) {
          await tester.tap(find.byTooltip('Audio tracks'));
          await tester.pumpAndSettle();
          expect(find.text('Audio chapters'), findsOneWidget);
          await tester.tap(find.text('Departure'));
          await tester.pumpAndSettle();
          expect(find.text('Departure'), findsOneWidget);
          await tester.tap(find.byTooltip('Next recording'));
          await tester.pumpAndSettle();
          expect(find.text('Two'), findsOneWidget);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.runAsync(() => dir.delete(recursive: true));
      }
    });
  }
}
