import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test(
    'One shelf across devices, offline restart, rewinds and concurrent edits',
    () async {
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
      Future<void> pull() async =>
          desk.refresh(desktop, await pc.books(), () {});
      Future<void> refresh() async =>
          shelf.refresh(mobile, await tablet.books(), () {});
      await pull();
      await refresh();
      final sourceBook = shelf.items.single.source!;
      final local = await mobile.downloadBook(
        sourceBook.server,
        sourceBook.entry,
      );
      await refresh();
      expect(shelf.items.single.location, 'Available offline');
      expect(desk.items.single.local, isNull);
      expect(shelf.items.single.canSync, isTrue);
      for (final ms in [2100, 900]) {
        await tablet.saveProgress(
          local,
          ReadingProgress(positionMs: ms, speed: 1.75),
        );
        await refresh();
        await pull();
        expect(desk.items.single.progress.positionMs, ms);
        expect(desk.items.single.status, SyncState.synced);
        expect((await pc.savedPosition(local.id)).positionMs, 0);
      }
      expect(desk.recent, desk.items.single.key);
      expect(
        ShelfItem.filter(
          shelf.items,
          '  DomAin   lan ',
          ShelfFilter.inProgress,
          ShelfSort.author,
          null,
        ),
        shelf.items,
      );
      expect(
        ShelfItem.filter(
          desk.items,
          '',
          ShelfFilter.onDevice,
          ShelfSort.recent,
          null,
        ),
        isEmpty,
      );
      final stream = await desktop.openBook(
        desktop.servers.single,
        desk.items.single.source!.entry,
      );
      final sync = (await ReadingSync.find(pc, stream))!;
      final read = await sync.resolve(
        await pc.progress(stream),
        (a, b) async => fail('unexpected conflict'),
      );
      expect(read.positionMs, 900);
      expect(read.speed, 1);
      await desktop.releasePlayback(stream);
      await server.stop();
      await tablet.saveProgress(
        local,
        const ReadingProgress(positionMs: 1600, speed: 1.75),
      );
      await refresh();
      expect(shelf.offline, isTrue);
      expect(shelf.items.single.local, isNotNull);
      await start(port);
      shelf = UnifiedShelf(tablet);
      await refresh();
      expect(shelf.offline, isFalse);
      await pull();
      expect((await pc.progress(stream)).positionMs, 1600);
      await pc.saveProgress(stream, const ReadingProgress(positionMs: 400));
      await pull();
      await refresh();
      expect((await tablet.progress(local)).positionMs, 400);
      expect((await tablet.progress(local)).speed, 1.75);
      await pc.saveProgress(stream, const ReadingProgress(positionMs: 1100));
      await tablet.saveProgress(
        local,
        const ReadingProgress(positionMs: 3200, speed: 1.75),
      );
      await pull();
      await refresh();
      expect(shelf.items.single.status, SyncState.conflict);
      await pull();
      expect((await pc.progress(stream)).positionMs, 1100);
      expect((await tablet.progress(local)).positionMs, 3200);
      final manifest = File('${local.directory}/book.json');
      await manifest.writeAsString(' ', mode: FileMode.append);
      await refresh();
      expect(shelf.items, hasLength(2));
      expect(shelf.items.where((i) => i.canSync), isEmpty);
      expect(shelf.items.last.differentEdition, isTrue);
      await expectLater(
        mobile.openBook(sourceBook.server, sourceBook.entry),
        throwsA(isA<RemoteLibraryException>()),
      );
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
