import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/pagination.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Pages preserve every original UTF-16 offset across runs, illustrations and font changes',
    (tester) async {
      final blocks = [
        BookBlock(
          id: 'title',
          kind: 'h1',
          chapter: 'River',
          runs: const [BookRun(text: 'River')],
        ),
        BookBlock(
          id: 'body',
          kind: 'p',
          chapter: 'River',
          runs: [
            const BookRun(text: 'Morning came. ', italic: true),
            BookRun(
              text: 'The reeds stir in the wind. 海岸 🌊 مرحبا بالعالم \n' * 32,
              bold: true,
            ),
            const BookRun(text: 'The end.', underline: true),
          ],
        ),
        BookBlock(
          id: 'art',
          kind: 'image',
          chapter: 'River',
          image: 'cover.png',
          runs: const [],
        ),
        BookBlock(
          id: 'tail',
          kind: 'blockquote',
          chapter: 'River',
          runs: [BookRun(text: 'After the rain. ' * 10)],
        ),
      ];
      PageMap measure(double width, double scale) => PageMap.compose(
        blocks: blocks,
        first: 0,
        until: blocks.length,
        size: Size(width, 310),
        theme: ThemeData(),
        preferences: const ReaderPreferences(justify: true),
        scaler: TextScaler.linear(scale),
        direction: TextDirection.ltr,
      );
      final narrow = measure(260, 1.25), wide = measure(600, 1);
      expect(narrow.pages.length, greaterThan(wide.pages.length));
      for (final map in [narrow, wide]) {
        final all = map.pages.expand((p) => p).toList();
        expect(all.where((p) => p.imageHeight > 0).length, 1);
        for (final (index, block) in blocks.indexed) {
          final parts = all.where((p) => p.block == index).toList();
          expect(parts, isNotEmpty);
          expect(
            parts.map((p) => block.text.substring(p.start, p.end)).join(),
            block.text,
          );
          for (final part in parts) {
            final page = map.pages[map.locate(index, part.start)];
            expect(page, contains(part));
            if (part.end > part.start) {
              expect(map.pages[map.locate(index, part.end - 1)], same(page));
              expect(
                block.text.codeUnitAt(part.start),
                isNot(inInclusiveRange(0xdc00, 0xdfff)),
              );
            }
          }
        }
      }
      const offset = 511;
      for (final map in [narrow, wide]) {
        expect(
          map.pages[map.locate(1, offset)].any(
            (part) => part.contains(1, offset),
          ),
          isTrue,
        );
      }
    },
  );
  test(
    'Reader preferences preserve per-mode layout and bound imported spacing',
    () {
      final next = ReaderPreferences.fromJson({
        'schemaVersion': 1,
        'readerMode': 'read',
        'readLayout': 'spread',
        'combinedLayout': 'pages',
        'margin': 300,
        'paragraphGap': -2,
        'justify': true,
      });
      final prefs = ReaderPreferences.fromJson(next.toJson());
      expect(prefs.readerMode, ReaderMode.read);
      expect(prefs.layoutFor(ReaderMode.read), PageLayout.spread);
      expect(prefs.layoutFor(ReaderMode.combined), PageLayout.pages);
      expect(prefs.margin, 48);
      expect(prefs.paragraphGap, 0);
      expect(prefs.justify, isTrue);
      expect(ReaderPreferences.fromJson({}).readerMode, ReaderMode.combined);
    },
  );
}
