import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';

import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/editions_page.dart';
import 'package:audiosubs_reader/reading_plan.dart';

import 'package:flutter/material.dart';

import 'package:audiosubs_reader/book_details.dart';

import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ReaderBook book(String id, List<String> text, {int ms = 0}) => ReaderBook(
    id: id,
    title: 'The Journey',
    author: 'Ana',
    directory: '',
    blocks: [
      for (final (i, line) in text.indexed)
        BookBlock(
          id: 'b$i',
          chapter: 'One',
          kind: 'p',
          runs: [BookRun(text: line)],
        ),
    ],
    tracks: ms == 0
        ? []
        : [AudioTrack(path: '$id.mp3', title: 'Start', durationMs: ms)],
    cues: [],
    alignment: {},
  );

  test('Passages survive front matter, whitespace and UTF-16 offsets, repeated text fails closed', () {
    final a = book('a', ['Some  🐈 friends']);
    final b = book('b', ['Preface', 'Some 🐈 friends']);
    final p = matchText(a, b, const TextPlace(0, 9));
    expect(p.block, 1);
    expect(p.offset, 8);
    expect(
      () => matchText(
        a,
        book('b', ['Some 🐈 friends', 'Some 🐈 friends']),
        pAtStart,
      ),
      throwsFormatException,
    );
    expect(
      () => matchText(a, book('b', ['Different translation']), pAtStart),
      throwsFormatException,
    );
    expect(
      matchText(
        book('a', ['Hello', 'Turn']),
        book('b', ['Turn', 'Hello', 'Turn']),
        const TextPlace(1, 2),
      ).block,
      2,
    );
  });

  test('Reject incompatible recordings and malformed groups', () {
    expect(
      () => matchAudio(
        book('a', [], ms: 10000),
        book('b', [], ms: 41000),
        const ReadingProgress(positionMs: 5000),
        1,
      ),
      throwsFormatException,
    );
    expect(
      () => BookDetails.parse({'editionGroup': 'Book name'}),
      throwsFormatException,
    );
  });

  test(
    'Separate formats link reversibly and positions copy only after review',
    () async {
      final root = await Directory.systemTemp.createTemp('edition-test');
      addTearDown(() => root.delete(recursive: true));
      final lib = BookLibrary(await Directory('${root.path}/books').create());
      final books = [
        book('e', ['Page one']),
        book('a', [], ms: 20000),
        book('p', ['Title', 'Page one'], ms: 20200),
      ];
      for (final b in books) {
        await Directory('${root.path}/${b.id}').create();
        await File('${root.path}/${b.id}/book.json').writeAsString(b.id);
      }
      final local = [
        for (final b in books)
          ReaderBook(
            id: b.id,
            title: b.title,
            author: b.author,
            blocks: b.blocks,
            tracks: b.tracks,
            cues: [],
            directory: '${root.path}/${b.id}',
            alignment: {},
          ),
      ];
      final shelf = UnifiedShelf(lib);
      await shelf.merge(local, null);
      final ed = Editions(shelf);
      final e = shelf.items[0], a = shelf.items[1], p = shelf.items[2];
      await shelf.saveDetails(
        e,
        const BookDetails(favorite: true, series: "Morning", number: 2),
      );
      await ed.link(e, a);
      await ed.link(a, p);
      final changes = EditionSuggestions(e, p);
      expect(changes.fields.keys, ['Series']);
      await ed.fill(changes, {'Series', 'Author'});
      expect(p.details.seriesLabel, 'Morning · #2');
      expect(p.details.favorite, isFalse);
      expect(EditionSuggestions(e, p).fields, isEmpty);
      await expectLater(ed.fill(changes, {'Series'}), throwsFormatException);
      await shelf.changePlan(e, (r) => r.atText(const TextPlace(0, 3)));
      await shelf.changePlan(p, (r) => r.rate(4).place(77));
      a.progress = const ReadingProgress(positionMs: 7777);
      p.progress = const ReadingProgress(speed: 1.5);
      await lib.savePosition('a', a.progress);
      await lib.savePosition('p', p.progress);
      expect(ed.fold(shelf.items, a.key), [a]);
      expect(ShelfItem.duplicateItems(shelf.items), isEmpty);
      expect(e.details.favorite, isTrue);
      final change = await ed.preview(e, p, text: true);
      expect(p.plan.textPlace, isNull);
      await shelf.changePlan(p, (r) => r.atText(pAtStart));
      await expectLater(ed.apply(change), throwsFormatException);
      await ed.apply(await ed.preview(e, p, text: true));
      await ed.apply(await ed.preview(a, p, text: false));
      final after = UnifiedShelf(lib);
      await after.merge(local, null);
      final target = after.items.last;
      expect(target.plan.textPlace?.block, 1);
      expect(target.plan.rating, 4);
      expect(target.plan.rank, 77);
      expect(target.progress.positionMs, 7777);
      expect(target.progress.speed, 1.5);
      expect(Editions(after).members(target), hasLength(3));
      await Editions(after).unlink(target);
      expect(Editions(after).members(target), hasLength(1));
      expect(after.items.first.plan.textPlace?.block, 0);
      expect(after.items[1].progress.positionMs, 7777);
    },
  );

  for (final width in [320.0, 1140.0]) {
    testWidgets('Edition review at $width and large type', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 940);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final shelf = UnifiedShelf(BookLibrary(Directory('unused')));
      shelf.items = [
        ShelfItem(local: book('a', ['Blue'])),
        ShelfItem(local: book('b', [], ms: 20000)),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 940),
              textScaler: const TextScaler.linear(1.4),
            ),
            child: EditionsPage(
              model: Editions(shelf),
              initial: shelf.items.first,
            ),
          ),
        ),
      );
      expect(find.text('Matching titles'), findsOneWidget);
      if (width < 400) {
        await tester.drag(find.byType(ListView), const Offset(0, -530));
        await tester.pumpAndSettle();
      }
      expect(find.text('Link edition'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pump();
      expect(find.text('No other editions found.'), findsOneWidget);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 940),
              textScaler: const TextScaler.linear(1.4),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: LinkedFormats(shelf.items, preferred: shelf.items.last),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Selected'), findsOneWidget);
      expect(find.textContaining('Default'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

const pAtStart = TextPlace(0, 0);
