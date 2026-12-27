import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/appearance_panel.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_navigation.dart';
import 'package:audiosubs_reader/reading_text.dart';
import 'package:audiosubs_reader/timing_calibration.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'continuous_highlight_test.dart' show sample, text;
import 'reader_audio_fixture.dart';

class _PreviewPreferences extends ChangeNotifier
    implements AppearanceController {
  @override
  ReaderPreferences value = const ReaderPreferences();
  @override
  Future<void> update(ReaderPreferences next) async {
    value = next;
    notifyListeners();
  }

  @override
  Future<void> flush() async {}
}

void main() {
  setUpReaderAudio();
  const dual = HighlightRangeMode.dual;

  test('punctuation stays with the sentence and dialogue tag', () {
    for (final (source, token, expected) in [
      (
        'Hello. Dr. J. R. Cole paid 3.50 dollars. Then left.',
        'Cole',
        'Dr. J. R. Cole paid 3.50 dollars.',
      ),
      (
        'He said, “Really?!” she whispered. Next.',
        'she',
        'He said, “Really?!” she whispered.',
      ),
      ('Wait... please. Never mind… Next.', 'please', 'Wait... please.'),
      ('He saw the U.S. Navy. Next.', 'Navy', 'He saw the U.S. Navy.'),
      ('Meet at 8:30 a.m. today. Go.', 'today', 'Meet at 8:30 a.m. today.'),
      ('No. 7 and 8. Next.', 'and', 'No. 7 and 8.'),
      ('「走吧！」明天。', '走', '「走吧！」'),
      ('A line\r\nAnother one.', 'one', 'Another one.'),
    ]) {
      final i = source.indexOf(token);
      for (final mode in [dual, HighlightRangeMode.sentence]) {
        expect(
          readerHighlightRange(
            source,
            i,
            i + token.length,
            mode,
          ).textInside(source),
          expected,
        );
      }
    }
    const numeric = 'Price 1,200.50 at 9:30, before fees.';
    expect(
      readerHighlightRange(
        numeric,
        17,
        20,
        HighlightRangeMode.phrase,
      ).textInside(numeric),
      'Price 1,200.50 at 9:30,',
    );
  });
  test('previous and next use the same abbreviation and ellipsis boundaries as Dual', () {
    const words = 'Dr. Gray waited... then smiled. Go!';
    final tokens = RegExp(r'\w+').allMatches(words).toList();
    final book = ReaderBook(
      id: 'sample',
      title: 'Sample',
      author: '',
      directory: '.',
      blocks: [
        BookBlock(
          id: 'b',
          chapter: 'One',
          kind: 'p',
          runs: const [BookRun(text: words)],
        ),
      ],
      tracks: sample().tracks,
      cues: [
        for (final (i, t) in tokens.indexed)
          BookCue(
            track: 0,
            startMs: i * 500,
            endMs: i * 500 + 300,
            blockId: 'b',
            start: t.start,
            end: t.end,
          ),
      ],
      alignment: const {},
    );
    final nav = ReadingNavigation(book);
    expect(nav.step(0, 0, forward: true), book.cues.last);
    expect(nav.step(0, 2500, forward: false), book.cues.first);
    final h = NarrationHighlight(book, {'b': 0});
    expect(h.at(0, 440, dual), book.cues.first);
    expect(h.at(0, 1420, dual), book.cues[2]);
    expect(h.at(0, 2490, dual), isNull);
  });
  test('hold only bridges within one track and paragraph', () {
    final book = sample();
    final h = NarrationHighlight(book, {'a': 0, 'b': 1});
    expect(h.at(0, 2590, dual), isNull);
    expect(h.at(0, 2590, dual, hold: true), book.cues[3]);
    expect(h.at(0, 2590, HighlightRangeMode.word, hold: true), isNull);
    expect(h.at(0, 4700, dual, hold: true), isNull);
    expect(h.at(0, 5500, dual, hold: true), isNull);
  });
  test('calibration uses wall time and bounds local settings', () {
    final d = const DisplayTiming().adjust(100).adjust(-25, book: 'A');
    expect(d.visualPosition(1000, 2, 'B'), 800);
    expect(d.visualPosition(1000, 2, 'A'), 1050);
    expect(d.inherit('A').visualPosition(1000, .5, 'A'), 950);
    expect(d.adjust(9999).deviceMs, 1000);
    final copy = ReaderPreferences.fromJson(
      ReaderPreferences(
        highlightRange: dual,
        holdPassage: true,
        focusParagraph: true,
        motion: FollowMotion.still,
        followBand: FollowBand.lower,
        timing: d,
      ).toJson(),
    );
    expect(copy.timing.forBook('A'), -25);
    expect(copy.timing.forBook('B'), 100);
    expect(copy.holdPassage && copy.focusParagraph && copy.dual, isTrue);
    expect(copy.followBand, FollowBand.lower);
    expect(copy.motion, FollowMotion.still);
    expect(
      ReaderPreferences.fromJson({
        'schemaVersion': 1,
        'highlightRange': 'phrase',
        'displayTiming': {
          'deviceMs': '200',
          'books': {'A': true, 'B': -60000},
        },
      }).timing.forBook('B'),
      -1000,
    );
    expect(
      ReaderPreferences.fromJson({
        'schemaVersion': 1,
        'highlightRange': 'phrase',
      }).highlightRange,
      HighlightRangeMode.phrase,
    );
  });
  test('following leaves space ahead and stays inside the viewport', () {
    for (final band in FollowBand.values) {
      for (final size in [40.0, 100.0, 800.0]) {
        final zone = followWindow(size, 36, band.anchor);
        final y = (size - 36) * band.anchor;
        expect(zone.top, inInclusiveRange(0.0, y));
        expect(zone.bottom, inInclusiveRange(y + 36, size));
      }
    }
  });

  Future<AppearanceController> setup(WidgetTester t) async {
    final dir = (await t.runAsync(
      () => Directory.systemTemp.createTemp('reader-comfort-'),
    ))!;
    final file = File('${dir.path}/settings.json');
    final prefs = (await t.runAsync(() => AppearanceController.load(file)))!;
    addTearDown(() async {
      prefs.dispose();
      await dir.delete(recursive: true);
    });
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    return prefs;
  }

  testWidgets(
    'the underline clears on the exact tick even when the sentence anchor stays the same',
    (t) async {
      final prefs = await setup(t);
      await t.runAsync(
        () => prefs.update(
          prefs.value.copyWith(
            highlightRange: dual,
            timing: const DisplayTiming(deviceMs: 100),
          ),
        ),
      );
      final saved = <ReadingProgress>[];
      t.view.physicalSize = const Size(390, 844);
      await t.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            book: sample(),
            progress: const ReadingProgress(positionMs: 280),
            appearance: prefs,
            onProgress: (p) async {
              saved.add(p);
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byIcon(Icons.play_arrow));
      await t.pump();
      Future<void> tick(int ms, String? accent) async {
        nativePosition = ms;
        await t.pump(const Duration(milliseconds: 55));
        await t.pump();
        final active = t
            .widgetList<ReadingMarker>(find.byType(ReadingMarker))
            .firstWhere((m) => m.range.isValid && !m.range.isCollapsed);
        expect(active.range.textInside(text), 'Light falls, birds sing.');
        final rich = (active.child! as Text).textSpan! as TextSpan;
        final marked = rich.children!.cast<TextSpan>().where(
          (s) =>
              s.style?.decoration?.contains(TextDecoration.underline) ?? false,
        );
        expect(
          marked.map((s) => s.text).join(),
          accent ?? '',
          reason: '$ms ms',
        );
        if (accent == 'falls') {
          expect(marked.first.style?.fontStyle, FontStyle.italic);
        }
      }

      await tick(399, 'Light');
      await tick(400, null);
      await tick(899, null);
      await tick(900, 'falls');
      await tick(1200, null);
      await t.runAsync(
        () => prefs.update(
          prefs.value.copyWith(combinedLayout: PageLayout.pages),
        ),
      );
      await t.pumpAndSettle();
      await tick(1799, 'birds');
      await tick(1999, 'birds');
      await tick(2000, null);
      await t.tap(find.byIcon(Icons.pause));
      await t.pumpAndSettle();
      expect(saved.last.positionMs, 2000);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );

  testWidgets(
    'appearance and calibration work on a narrow screen and cancel cleanly',
    (t) async {
      final prefs = _PreviewPreferences();
      addTearDown(prefs.dispose);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      t.view.physicalSize = const Size(320, 610);
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => showAppearancePanel(ctx, prefs),
                    child: const Text('Open'),
                  ),
                  TextButton(
                    onPressed: () => showTimingCalibration(
                      ctx,
                      prefs,
                      book: sample(),
                      position: 1600,
                    ),
                    child: const Text('Timing'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f.first);
        await t.pumpAndSettle();
        await t.tap(f.first);
        await t.pumpAndSettle();
      }

      await tap(find.text('Open'));
      await tap(find.text('Highlight'));
      await tap(find.text('Dual'));
      await tap(find.byTooltip('Preview highlighting'));
      await t.pump(const Duration(seconds: 4));
      expect(prefs.value.dual, isTrue);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(find.text('Timing'));
      await tap(find.byTooltip('25 ms later'));
      await tap(find.text('Cancel'));
      expect(prefs.value.timing.deviceMs, 0);
      await tap(find.text('Timing'));
      await tap(find.text('Only this book'));
      await tap(find.byTooltip('25 ms earlier'));
      await tap(find.text('Apply'));
      expect(prefs.value.timing.forBook('pause'), -25);
      expect(prefs.value.timing.deviceMs, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
}
