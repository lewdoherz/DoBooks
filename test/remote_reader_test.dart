import 'dart:async';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  const playerChannel = MethodChannel('xyz.luan/audioplayers');
  String? events;
  var nativePosition = 3000;
  Future<void> emit(String event, dynamic value) async {
    final completed = Completer<void>();
    messenger.handlePlatformMessage(
      events!,
      codec.encodeSuccessEnvelope({'event': event, 'value': value}),
      (_) => completed.complete(),
    );
    await completed.future;
  }

  setUp(() {
    events = null;
    nativePosition = 3000;
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers.global/events',
      'audiosubs_reader/display',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('audiosubs_reader/audio'),
      (call) async => call.method == 'requestFocus' ? true : null,
    );
    messenger.setMockMethodCallHandler(playerChannel, (call) async {
      if (call.method == 'create') {
        events =
            'xyz.luan/audioplayers/events/${(call.arguments as Map)['playerId']}';
        messenger.setMockMethodCallHandler(
          MethodChannel(events!),
          (_) async => null,
        );
      } else if (call.method == 'setSourceUrl') {
        await emit('audio.onPrepared', true);
      } else if (call.method == 'seek') {
        nativePosition = (call.arguments as Map)['position'] as int;
        await emit('audio.onSeekComplete', true);
      } else if (call.method == 'getDuration') {
        return 10000;
      } else if (call.method == 'getCurrentPosition') {
        return nativePosition;
      }
      return null;
    });
  });
  tearDown(() {
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers.global/events',
      'xyz.luan/audioplayers',
      'audiosubs_reader/display',
      'audiosubs_reader/audio',
      if (events != null) events!,
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });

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
