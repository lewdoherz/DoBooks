import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_names.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('catalog fast path has the same punctuation and Unicode rules', () {
    final apostrophe = RegExp(r"['’‘]");
    final separators = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);
    for (final input in [
      for (var i = 0; i < 256; i++)
        'A  ’ ${String.fromCharCode(i)}-B ${String.fromCharCode(i)}C',
      for (var i = 0x2000; i <= 0x206f; i++) 'A${String.fromCharCode(i)}B',
      '   ¡Mañana! — Vol. ²',
      '‘L’Île’   d’Or’',
      '東京 / 京',
      'Καλοκαίρι',
      'e\u0301té ٢',
      'Óscar — Сказки',
      'City 🎧 of dreams',
      ' A ’B / C ’ ',
    ]) {
      final reference = input
          .toLowerCase()
          .replaceAll(apostrophe, '')
          .replaceAll(separators, ' ')
          .trim();
      expect(catalogName(input), reference, reason: input);
    }
  });

  test('a third independent edition identifies every matching linked copy', () {
    ShelfItem make(String id) => ShelfItem(
      local: ReaderBook.fromJson(
        serverManifest(id: id, title: 'L’Île', author: 'Jules Verne'),
        '.',
      ),
    );
    final a = make('a'), b = make('b'), c = make('c');
    a.record = b.record = const ShelfRecord(
      value: BookDetails(editionGroup: 'together'),
    );
    expect(ShelfItem.duplicateItems([a, b]), isEmpty);
    for (final books in [
      [a, b, c],
      [c, a, b],
      [a, c, b],
    ]) {
      expect(ShelfItem.duplicateItems(books), unorderedEquals([a, b, c]));
    }
  });

  test('edits invalidate search, sort, duplicate and related edition keys immediately', () {
    ShelfItem make(String id, String title) => ShelfItem(
      local: ReaderBook.fromJson(
        serverManifest(id: id, title: title, author: 'Jane Doe'),
        '.',
      ),
    );
    final a = make('one', 'A Journey'), b = make('two', 'The Ocean');
    final books = [a, b];
    List<ShelfItem> find(String query) =>
        ShelfItem.filter(books, query, ShelfFilter.all, ShelfSort.title, null);
    expect(find('').first, a);
    expect(find('morning'), isEmpty);
    expect(ShelfItem.duplicateItems(books), isEmpty);
    expect(Editions.suggested(a, b), false);
    b.record = const ShelfRecord(
      value: BookDetails(
        title: 'A Journey',
        narrator: 'Mañana',
        series: 'Sunrise',
        collections: ['Morning'],
      ),
    );
    expect(find('Sunrise Mañana MORNING'), [b]);
    expect(find('Ocean'), [b]);
    expect(ShelfItem.duplicateItems(books), unorderedEquals(books));
    expect(Editions.suggested(a, b), true);
    b.record = const ShelfRecord(
      value: BookDetails(title: 'A Book', author: 'New name'),
    );
    expect(find('').first, b);
    expect(find('morning'), isEmpty);
    expect(ShelfItem.duplicateItems(books), isEmpty);
    expect(Editions.suggested(a, b), false);
    b.record = const ShelfRecord(
      value: BookDetails(title: 'A Journey (Illustrated)'),
    );
    expect(Editions.suggested(a, b), true);
    expect(ShelfItem.duplicateItems(books), isEmpty);
  });

  test('large online shelf reopens sparse progress, legacy positions, plans and details', () async {
    final root = await Directory.systemTemp.createTemp('sparse-shelf-');
    addTearDown(() => root.delete(recursive: true));
    final src = await Directory('${root.path}/source').create();
    for (var i = 0; i < 130; i++) {
      await serverPackage(
        src,
        id: 'item_$i',
        title: 'Title $i',
        filename: '$i.abook',
      );
    }
    final server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: src,
        configurationDirectory: Directory('${root.path}/config'),
        port: 0,
        syncProgress: true,
      ),
    );
    addTearDown(server.stop);
    final library = BookLibrary(
      await Directory('${root.path}/device/books').create(recursive: true),
    );
    final remote = await RemoteLibrary.open(library);
    addTearDown(remote.close);
    final paired = await remote.pair(
      name: 'Desktop',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    await remote.refresh(paired);
    final shelf = UnifiedShelf(library);
    await shelf.merge([], remote);
    expect(shelf.items, hasLength(130));
    ShelfItem item(UnifiedShelf s, int i) =>
        s.items.firstWhere((b) => b.id == 'item_$i');
    await shelf.saveDetails(
      item(shelf, 80),
      const BookDetails(title: 'Changed title'),
    );
    await shelf.changePlan(item(shelf, 32), (p) => p.rate(4));
    await library.savePosition(
      'item_15',
      const ReadingProgress(positionMs: 748),
    );
    final legacy = File('${library.root.path}/item_124/progress.json');
    await legacy.parent.create();
    await legacy.writeAsString(
      jsonEncode(const ReadingProgress(positionMs: 345).toJson()),
    );
    final reopened = UnifiedShelf(library);
    await reopened.merge([], remote, reload: true);
    expect(item(reopened, 80).title, 'Changed title');
    expect(item(reopened, 32).plan.rating, 4);
    expect(item(reopened, 15).progress.positionMs, 748);
    expect(item(reopened, 124).progress.positionMs, 345);
    expect(await legacy.exists(), false);
    expect(item(reopened, 129).progress.positionMs, 0);
    expect(reopened.recent, isNotNull);
    await library.savePosition(
      'item_129',
      const ReadingProgress(positionMs: 937),
    );
    await reopened.merge([], remote, reload: true);
    expect(item(reopened, 129).progress.positionMs, 937);
    expect(
      await library.mostRecentId([for (var i = 0; i < 130; i++) 'item_$i']),
      isNotNull,
    );
    await expectLater(
      library.mostRecentId([...reopened.items.map((b) => b.id), '../bad']),
      throwsFormatException,
    );
  }, timeout: const Timeout(Duration(seconds: 90)));
}
