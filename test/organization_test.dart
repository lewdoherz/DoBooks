import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';

import 'dart:convert';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/backup.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('Organization follows the edition through a download, offline conflict and restore', () async {
    final root = await Directory.systemTemp.createTemp('unified-shelf-');
    addTearDown(() => root.delete(recursive: true));
    final source = await Directory('${root.path}/source').create();
    await serverPackage(source);
    Future<LibraryServer> start(int port) async {
      final server = await LibraryServer.start(
        LibraryServerOptions(
          libraryDirectory: source,
          configurationDirectory: Directory('${root.path}/config'),
          port: port,
          syncProgress: true,
        ),
      );
      addTearDown(server.stop);
      return server;
    }

    final server = await start(0);
    final port = server.port;
    Future<(BookLibrary, RemoteLibrary)> pair(String id) async {
      final lib = BookLibrary(
        await Directory('${root.path}/$id/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 30,
      );
      final remote = await RemoteLibrary.open(lib);
      addTearDown(remote.close);
      await remote.pair(
        name: id,
        baseUrl: 'http://127.0.0.1:$port',
        code: server.generatePairingCode().code,
        allowHttp: true,
      );
      return (lib, remote);
    }

    final (pc, desktop) = await pair('pc');
    final (tablet, mobile) = await pair('tablet');
    final desk = UnifiedShelf(pc);
    var shelf = UnifiedShelf(tablet);
    Future<void> pull() async => desk.refresh(desktop, await pc.books(), () {});
    Future<void> refresh() async =>
        shelf.refresh(mobile, await tablet.books(), () {});
    await pull();
    await refresh();
    final deskItem = desk.items.single;
    expect(deskItem.syncDetails, isTrue);
    final custom = BookDetails(
      title: 'Moonlight',
      author: 'Ada',
      narrator: 'Jean',
      series: 'Sky',
      number: 1.5,
      collections: const ['After dark', 'Commuting'],
      favorite: true,
      cover: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    await desk.saveDetails(deskItem, custom);
    await pull();
    expect(desk.items.single.record.pending, isFalse);
    await refresh();
    expect(shelf.items.single.details.same(custom), isTrue);
    expect(
      ShelfItem.filter(
        shelf.items,
        'JEAN skY',
        ShelfFilter.favorites,
        ShelfSort.recent,
        null,
        collection: 'After DARK',
      ),
      shelf.items,
    );
    final entry = shelf.items.single.source!;
    final book = await mobile.downloadBook(entry.server, entry.entry);
    await refresh();
    expect(shelf.items.single.details.seriesLabel, 'Sky · #1.5');
    expect(book.title, isNot('Moonlight'));
    await server.stop();
    await shelf.saveDetails(
      shelf.items.single,
      custom.organize(favorite: false),
    );
    await refresh();
    expect(shelf.offline, isTrue);
    await desk.saveDetails(
      desk.items.single,
      const BookDetails(title: 'Earth'),
    );
    await start(port);
    await pull();
    shelf = UnifiedShelf(tablet);
    await refresh();
    expect(shelf.items.single.detailsConflict?.value.title, 'Earth');
    expect(shelf.items.single.title, 'Moonlight');
    await shelf.saveDetails(
      shelf.items.single,
      shelf.items.single.details,
      keepDevice: true,
    );
    await refresh();
    await pull();
    expect(desk.items.single.title, 'Moonlight');
    expect(desk.items.single.details.favorite, isFalse);
    expect(desk.items.single.details.cover, custom.cover);
    final data = (await ReadingBackup.capture(
      pc,
      [],
      const ReaderPreferences(),
    )).encode();
    expect(utf8.decode(data), isNot(contains(entry.server.serverId)));
    expect(utf8.decode(data), isNot(contains('binding')));
    final backup = await ReadingBackup.read(Stream.value(data));
    final restored = BookLibrary(
      await Directory('${root.path}/restored/books').create(recursive: true),
    );
    final appearance = await AppearanceController.load(
      File('${root.path}/restored/look.json'),
    );
    addTearDown(appearance.dispose);
    await backup.restore(restored, [], appearance);
    final local = UnifiedShelf(restored);
    await local.merge([book], null);
    expect(local.items.single.details.same(desk.items.single.details), isTrue);
    await shelf.saveDetails(shelf.items.single, const BookDetails());
    await refresh();
    await desk.saveDetails(
      desk.items.single,
      const BookDetails(title: 'Other'),
    );
    await pull();
    expect(desk.items.single.detailsConflict, isNotNull);
    await desk.saveDetails(
      desk.items.single,
      desk.items.single.details,
      keepDevice: false,
    );
    expect(desk.items.single.title, book.title);
    await File('${book.directory}/book.json')
        .writeAsString(' ', mode: FileMode.append);
    await local.merge(await tablet.books(), null, reload: true);
    expect(local.items.single.details.title, isNull);
  }, timeout: const Timeout(Duration(minutes: 1)));
  test('Series order and invalid details', () {
    ShelfItem volume(double? n) =>
        ShelfItem(
            local: ReaderBook.fromJson(
              serverManifest(id: 'book', title: 'Book')
                ..['blocks'].removeLast(),
              'test',
            ),
          )
          ..record = ShelfRecord(
            value: BookDetails(series: 'Sky', number: n),
          );
    final items = ShelfItem.filter(
      [volume(null), volume(10), volume(2), volume(1.5)],
      '',
      ShelfFilter.unread,
      ShelfSort.recent,
      null,
      series: 'sky',
    );
    expect(items.map((e) => e.details.number), [1.5, 2, 10, null]);
    for (final value in <Map<String, dynamic>>[
      {'title': ' '},
      {'cover': 'abc'},
      {'number': 4},
      {'series': 'A', 'number': -1},
      {
        'collections': ['a' * 65],
      },
    ]) {
      expect(() => BookDetails.parse(value), throwsFormatException);
    }
  });
}
