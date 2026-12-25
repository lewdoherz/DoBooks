import 'dart:async';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'stream failure pauses at saved position and ignores late completion',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('remote-reader-'),
      ))!;
      final appearance = (await tester.runAsync(
        () => AppearanceController.load(
          File('${directory.path}/appearance.json'),
        ),
      ))!;
      final errors = StreamController<String>.broadcast(sync: true);
      final saved = <ReadingProgress>[];
      final book = ReaderBook(
        id: 'remote-reader',
        title: 'River bank',
        author: 'Public domain',
        directory: directory.path,
        blocks: [
          BookBlock(
            id: 'p',
            chapter: 'One',
            kind: 'p',
            runs: [const BookRun(text: 'The river was very quiet.')],
          ),
        ],
        tracks: const [
          AudioTrack(path: 'audio/one.wav', title: 'One', durationMs: 10000),
          AudioTrack(path: 'audio/two.wav', title: 'Two', durationMs: 10000),
        ],
        cues: const [
          BookCue(
            track: 0,
            startMs: 2000,
            endMs: 6000,
            blockId: 'p',
            start: 4,
            end: 9,
          ),
        ],
        alignment: const {},
        mediaUris: {
          'audio/one.wav': Uri.parse('http://127.0.0.1:1/private/0'),
          'audio/two.wav': Uri.parse('http://127.0.0.1:1/private/1'),
        },
        mediaErrors: errors.stream,
      );
      ReadingMarker marker() =>
          tester.widget<ReadingMarker>(find.byType(ReadingMarker).first);

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              book: book,
              progress: const ReadingProgress(positionMs: 3000),
              appearance: appearance,
              onProgress: (value) async {
                saved.add(value);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final size in const [
          Size(320, 640),
          Size(740, 340),
          Size(394, 853),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byType(SelectionArea)).height,
            greaterThan(size.height * .52),
          );
          expect(marker().range.textInside(book.blocks.first.text), 'river');
        }
        await tester.runAsync(
          () => appearance.update(
            appearance.value.copyWith(
              fontSize: 40,
              lineSpacing: LineSpacing.relaxed,
              highlightRange: HighlightRangeMode.sentence,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          marker().range.textInside(book.blocks.first.text),
          book.blocks.first.text,
        );
        await tester.runAsync(
          () => appearance.update(const ReaderPreferences()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Chapters'));
        await tester.pumpAndSettle();
        expect(find.text('Chapters'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('River bank'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Next track'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.play_arrow));
        await tester.pump();
        expect(find.byIcon(Icons.pause), findsOneWidget);
        expect(marker().range.textInside(book.blocks.first.text), 'river');
        errors.add(
          'Connection interrupted. Retry Play when the server is available.',
        );
        await emit('audio.onComplete', true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 6));
        expect(find.byIcon(Icons.pause), findsNothing);
        expect(find.byIcon(Icons.play_arrow), findsOneWidget);
        expect(saved.last.track, 0);
        expect(saved.last.positionMs, 3000);
        expect(marker().range, TextRange.empty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await errors.close();
        appearance.dispose();
        await tester.runAsync(() => directory.delete(recursive: true));
      }
    },
  );
}
