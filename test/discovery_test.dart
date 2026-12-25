import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/book_page.dart';
import 'package:audiosubs_reader/catalog_search.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

ShelfItem copy(String id, String title, {String author = 'A. Reader'}) =>
    ShelfItem(
      local: ReaderBook.fromJson(
        serverManifest(id: id, title: title, author: author)
          ..['blocks'].removeLast(),
        '.',
      ),
    );

class _Setting extends LookupSetting {
  _Setting(this.enabled) : super(Directory.systemTemp);
  bool enabled;
  @override
  Future<bool> read() async => enabled;
  @override
  Future<void> write(bool value) async {
    enabled = value;
  }
}

class _Catalog extends OpenLibrary {
  int calls = 0;
  int? downloaded;
  bool fail = false;
  @override
  Future<List<CatalogWork>> search(String title, String author) async {
    calls++;
    if (fail) throw OpenLibrary.unavailable;
    return [
      const CatalogWork(
        key: '/works/OL1W',
        title: 'The Lake',
        author: 'Alice Reader',
        year: 1920,
        cover: 24,
        editions: 3,
      ),
      const CatalogWork(
        key: '/works/OL2W',
        title: 'A Lake',
        author: 'Someone else',
      ),
    ];
  }

  @override
  Future<List<int>> editions(CatalogWork work) async => [24, 36, 48];
  @override
  Future<Uint8List> image(int id, {bool large = false}) async {
    if (large) downloaded = id;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
  }
}

void main() {
  test(
    'Matching respects editions, overrides, punctuation and non-Latin titles',
    () {
      final a = copy('a', 'North: South'),
          b = copy('b', 'North  South!'),
          c = copy('c', 'North South', author: 'Other');
      final sameId = copy('a', 'Unrelated'),
          d = copy('d', '茶'),
          e = copy('e', '本');
      b.record = const ShelfRecord(value: BookDetails(title: 'A new title'));
      final list = [a, b, c, sameId, d, e];
      expect(a.similar(list), [b, sameId]);
      expect(
        ShelfItem.filter(
          list,
          '',
          ShelfFilter.duplicates,
          ShelfSort.title,
          null,
        ),
        unorderedEquals([a, b, sameId]),
      );
      expect(ShelfItem.duplicateItems([a]), isEmpty);
      c.record = const ShelfRecord(value: BookDetails(author: 'A. Reader'));
      expect(a.similar(list), contains(c));
    },
  );

  test('Search limits fields, rejects malformed links and ranks close matches first', () async {
    final sent = <Uri>[];
    final api = OpenLibrary(
      fetch: (uri, maxBytes) async {
        sent.add(uri);
        return utf8.encode(
          jsonEncode(
            uri.path == '/search.json'
                ? {
                    'docs': [
                      {
                        'key': '/works/OL2W',
                        'title': 'Other',
                        'author_name': ['Bob'],
                      },
                      {
                        'key': '/works/OL3W',
                        'title': 'A & B',
                        'author_name': ['Jean'],
                        'cover_i': 5,
                      },
                      {'key': 'https://example.invalid/', 'title': 'Broken'},
                      {'key': '/works/OL3W/../file', 'title': 'Broken'},
                      {'key': '/works/OL4W', 'title': false},
                      null,
                    ],
                  }
                : {
                    'covers': [5, 7, 7, -1, '8', 12],
                  },
          ),
        );
      },
    );
    addTearDown(api.close);
    final hits = await api.search('A & B', 'Jean');
    expect(hits.length, 2);
    expect(hits.first.key, '/works/OL3W');
    expect(sent.first.queryParameters['title'], 'A & B');
    expect(
      sent.first.queryParameters.keys,
      unorderedEquals(['fields', 'title', 'author', 'limit']),
    );
    expect(await api.editions(hits.first), [5, 7, 12]);
    expect(sent.last.path, '/works/OL3W.json');
    for (final uri in [
      'http://openlibrary.org/a',
      'https://openlibrary.org.invalid/a',
      'https://example.org/a',
      'https://guest@openlibrary.org/a',
    ]) {
      expect(OpenLibrary.allowed(Uri.parse(uri)), isFalse);
    }
    await expectLater(api.image(-1), throwsA(isA<CatalogFailure>()));
  });

  test(
    'The device lookup preference defaults to off and can be removed',
    () async {
      final temp = await Directory.systemTemp.createTemp('dobooks-preference-');
      addTearDown(() => temp.delete(recursive: true));
      final pref = LookupSetting(Directory('${temp.path}/books'));
      expect(await pref.read(), false);
      await pref.write(true);
      expect(await LookupSetting(Directory('${temp.path}/books')).read(), true);
      await pref.write(false);
      expect(await pref.read(), false);
    },
  );

  for (final width in [320, 1020]) {
    testWidgets(
      'Review online results and apply only selected fields at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), 820);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final book = copy('book', 'Lake')
          ..record = const ShelfRecord(
            value: BookDetails(
              title: 'My lake',
              narrator: 'Voice',
              favorite: true,
              collections: ['Gift'],
              series: 'Journeys',
              number: 3,
            ),
          );
        final other = copy('other', 'Lake');
        final api = _Catalog();
        final setting = _Setting(width > 500);
        await tester.pumpWidget(
          MaterialApp(
            home: BookPage(
              book: book,
              books: [book, other],
              setting: setting,
              api: api,
              save: (value) async {
                book.record = book.record.edit(value);
              },
              edit: (_) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f.first);
          await tester.pumpAndSettle();
          await tester.tap(f.first);
          await tester.pumpAndSettle();
        }

        expect(find.text('POSSIBLE DUPLICATES'), findsOneWidget);
        if (width < 500) {
          expect(api.calls, 0);
          await tap(find.text('Find online'));
        }
        expect(api.calls, 1);
        expect(book.title, 'My lake');
        expect(find.textContaining('1920'), findsOneWidget);
        await tap(find.text('See all 2 results'));
        expect(find.text('A Lake'), findsOneWidget);
        await tap(find.text('The Lake').last);
        tester.view.physicalSize = Size(width < 500 ? 1000 : 320, 820);
        await tester.pumpAndSettle();
        expect(api.calls, 1);
        await tap(find.text('More covers'));
        await tap(find.byKey(const ValueKey(36)));
        await tap(find.text('Apply selection'));
        expect(book.details.title, 'My lake');
        expect(book.author, 'Alice Reader');
        expect(book.details.favorite, isTrue);
        expect(book.details.collections, ['Gift']);
        expect(book.details.seriesLabel, 'Journeys · #3');
        expect(book.details.narrator, 'Voice');
        expect(book.details.cover, isNotNull);
        expect(api.downloaded, 36);
        expect(tester.takeException(), isNull);
        api.fail = true;
        await tap(find.text('Find online'));
        expect(
          find.textContaining('Open Library is unavailable'),
          findsOneWidget,
        );
        await tap(find.byTooltip('Close search'));
        await tap(find.text('Automatic lookup'));
        expect(setting.enabled, width < 500);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
