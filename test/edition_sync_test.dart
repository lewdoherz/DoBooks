import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_media.dart';

import 'package:audiosubs_reader/editions.dart';

import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/reading_sync.dart';

import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('Links and both copied positions reach a second device', () async {
    final root = await Directory.systemTemp.createTemp('unified-shelf-');
    addTearDown(() => root.delete(recursive: true));
    final source = await Directory('${root.path}/source').create();
    await serverPackage(source);
    await serverPackage(source, filename: 'another.abook', id: 'second');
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
    final pairings = Editions(desk);
    expect(desk.items.length, 2);
    final a = desk.items.first, b = desk.items.last;
    expect(a.source!.entry.editionLinks, isTrue);
    await pairings.link(a, b);
    await desk.changePlan(a, (p) => p.atText(const TextPlace(0, 4)));
    final index = await desktop.indexBook(a.source!.server, a.source!.entry);
    final sync = PositionSync(pc, a.source!, index.tracks);
    await sync.resolve(a.progress, null);
    a.progress = const ReadingProgress(positionMs: 1245);
    await pc.savePosition(a.id, a.progress);
    sync.schedule(a.progress);
    await sync.flush();
    await pull();
    await refresh();
    expect(shelf.items.first.related(shelf.items.last), isTrue);
    expect(Editions(shelf).fold(shelf.items, null), hasLength(1));
    final first = desk.items.first, second = desk.items.last;
    await pairings.apply(await pairings.preview(first, second, text: true));
    await pairings.apply(await pairings.preview(first, second, text: false));
    await pull();
    await refresh();
    for (final item in shelf.items) {
      expect(item.plan.textPlace?.offset, 4);
      expect(item.progress.positionMs, 1245);
    }
    // A pre-0.28 client posts the fields it knows, omitting editionLinks.
    final linked = shelf.items.first;
    final sourceBook = linked.source!;
    final client = RemoteTransport.client();
    addTearDown(() => client.close(force: true));
    final response = await RemoteTransport.json(
      client,
      sourceBook.server,
      ['v1', 'books', linked.id, sourceBook.entry.revision, 'details'],
      body: {
        'version': linked.record.version,
        'value': {'favorite': true},
      },
    );
    expect(response['accepted'], isTrue);
    await refresh();
    expect(shelf.items.first.details.favorite, isTrue);
    expect(shelf.items.first.related(shelf.items.last), isTrue);
    await Editions(shelf).unlink(shelf.items.first);
    await refresh();
    await pull();
    expect(desk.items.first.related(desk.items.last), isFalse);
    expect(desk.items.last.plan.textPlace?.offset, 4);
    expect(desk.items.last.progress.positionMs, 1245);
  });
}
