import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/chapter_pages.dart';
import 'package:audiosubs_reader/chapters.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/library_review.dart';
import 'package:audiosubs_reader/pagination.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ShelfItem sample(String title, [String author = 'A. Author']) => ShelfItem(
  local: ReaderBook(
    id: title,
    title: title,
    author: author,
    directory: '',
    alignment: {},
    tracks: [],
    cues: [],
    blocks: [
      BookBlock(
        id: 'b',
        chapter: 'Chapter',
        kind: 'p',
        runs: [BookRun(text: 'This line wraps on the page. ' * 120)],
      ),
    ],
  ),
);

void main() {
  test('Match edition labels and subtitles, excluding different authors and numbered volumes', () {
    final first = sample('The Long Road (Resynced)');
    final similar = sample('The Long Road, Travels at night');
    final other = sample('The Long Road (Corrected)');
    final sequel = sample('The Long Road: Book II');
    final another = sample('The Long Road', 'B. Author');
    final unknown = sample('The Long Road', '');
    final list = [first, similar, other, sequel, another, unknown];
    final review = LibraryReview(list);
    expect(review.counts[ReviewKind.matches], 3);
    expect(review.counts[ReviewKind.author], 1);
    expect(review.counts[ReviewKind.artwork], 6);
    expect(Editions.suggested(first, similar), isTrue);
    expect(Editions.suggested(first, other), isTrue);
    expect(Editions.suggested(first, another), isFalse);
    expect(Editions.suggested(first, sequel), isFalse);
    for (final b in [first, similar, other]) {
      b.record = ShelfRecord(value: BookDetails(editionGroup: 'b' * 43));
    }
    final joined = LibraryReview(list);
    expect(joined.counts[ReviewKind.linked], 3);
    expect(joined.counts[ReviewKind.matches], 0);
  });
  for (final width in [320.0, 1080.0]) {
    testWidgets('Review filters at width $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final review = LibraryReview([
        sample('The Road Home'),
        sample('The Road Home (Revised)'),
        sample('The Shore', ''),
      ]);
      await tester.pumpWidget(MaterialApp(home: LibraryReviewPage(review)));
      await tester.tap(find.textContaining('Missing author  ·'));
      await tester.pumpAndSettle();
      expect(find.text('The Shore'), findsOneWidget);
      expect(find.text('The Road Home'), findsNothing);
      await tester.enterText(find.byType(TextField), 'lost');
      await tester.pump();
      expect(find.text('No books to review here.'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(find.text('The Shore'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'Edge controls respect direction and round trip through preferences',
    () {
      expect(PageTaps.standard.step(76, 100, rtl: false, reversed: false), 0);
      expect(PageTaps.wide.step(76, 100, rtl: false, reversed: false), 1);
      expect(PageTaps.wide.step(76, 100, rtl: true, reversed: false), -1);
      expect(PageTaps.wide.step(76, 100, rtl: true, reversed: true), 1);
      expect(PageTaps.off.step(99, 100, rtl: false, reversed: false), 0);
      final saved = ReaderPreferences.fromJson(
        const ReaderPreferences(
          pageTaps: PageTaps.off,
          reverseTaps: true,
          swipePages: false,
          pinControls: true,
        ).copyWith(fontSize: 22).toJson(),
      );
      expect(saved.pageTaps, PageTaps.off);
      expect(saved.swipePages, isFalse);
      expect(saved.reverseTaps && saved.pinControls, isTrue);
    },
  );

  testWidgets('Page turns remain available when gestures are disabled', (
    tester,
  ) async {
    final book = sample('The long journey').local!;
    final locations = TextLocations(book, ChapterIndex(book));
    const origin = TextPlace(0, 0);
    int turns = 0;
    Future<void> show(ReaderPreferences prefs) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChapterPages(
            locations: locations,
            place: origin,
            preferences: prefs,
            spread: false,
            onTurn: (_) => turns++,
            render: (_) => const SizedBox(height: 8),
            canTurn: () => true,
          ),
        ),
      ),
    );
    await show(
      const ReaderPreferences(pageTaps: PageTaps.off, swipePages: false),
    );
    await tester.tapAt(const Offset(780, 120));
    await tester.dragFrom(const Offset(740, 175), const Offset(-315, 0));
    await tester.pumpAndSettle();
    expect(turns, 0);
    await tester.tap(find.byTooltip('Next page'));
    expect(turns, 1);
    await show(
      const ReaderPreferences(pageTaps: PageTaps.wide, reverseTaps: true),
    );
    await tester.tapAt(const Offset(186, 120));
    expect(turns, 2);
    await tester.dragFrom(const Offset(740, 175), const Offset(-315, 0));
    expect(turns, 3);
  });
}
