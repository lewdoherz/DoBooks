import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reading_sync.dart';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('paused handoff follows server versions, protects active devices and survives disconnection', () async {
    final root = await Directory.systemTemp.createTemp('history-test-');
    addTearDown(() => root.delete(recursive: true));
    final books = await Directory('${root.path}/source').create();
    await serverPackage(books);
    final config = Directory('${root.path}/config');
    Future<LibraryServer> startServer(int port) async {
      final server = await LibraryServer.start(
        LibraryServerOptions(
          libraryDirectory: books,
          configurationDirectory: config,
          port: port,
          syncProgress: true,
        ),
      );
      addTearDown(server.stop);
      return server;
    }

    final server = await startServer(0);
    final port = server.port;
    Future<(RemoteLibrary, UnifiedShelf, ListeningLog)> pair(String id) async {
      final lib = BookLibrary(
        await Directory('${root.path}/$id/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 30,
      );
      final r = await RemoteLibrary.open(lib);
      addTearDown(r.close);
      await r.pair(
        name: id,
        baseUrl: 'http://127.0.0.1:$port',
        code: server.generatePairingCode().code,
        allowHttp: true,
      );
      final shelf = UnifiedShelf(lib);
      await shelf.refresh(r, [], () {});
      expect(r.canSyncListening(r.servers.single), isTrue);
      return (r, shelf, ListeningLog(lib.root));
    }

    final (r1, s1, _) = await pair('pc');
    final (r2, s2, _) = await pair('tablet');
    const tracks = [
      AudioTrack(path: 'audio/one.mp3', title: 'One', durationMs: 4000),
    ];
    final pc = PositionSync(r1.library, s1.items.single.source!, tracks);
    final tab = PositionSync(r2.library, s2.items.single.source!, tracks);
    const start = ReadingProgress(speed: 1.5);
    const later = ReadingProgress(positionMs: 3300);
    const earlier = ReadingProgress(positionMs: 1150);
    await pc.resolve(start, (_, _) async => true);
    await tab.resolve(start, (_, _) async => true);
    PositionSync.deviceClass = 'PC';
    pc.schedule(later);
    await pc.flush();
    expect(pc.status.value, SyncState.synced);
    expect(await tab.handoff(start, () => false), isNull);
    expect(await tab.handoff(earlier, () => true), isNull);
    var checks = 0;
    expect(await tab.handoff(start, () => ++checks == 1), isNull);
    final picked = await tab.handoff(start, () => true);
    expect(picked?.positionMs, 3300);
    expect(picked?.speed, 1.5);
    expect(tab.lastDevice, 'PC');
    expect(tab.savedAt, greaterThan(0));
    expect(await tab.handoff(picked!, () => true), isNull);
    PositionSync.deviceClass = 'Tablet';
    tab.schedule(earlier);
    await tab.flush();
    await server.stop();
    expect(await pc.handoff(later, () => true), isNull);
    expect(pc.status.value, SyncState.offline);
    await startServer(port);
    expect((await pc.handoff(later, () => true))?.positionMs, 1150);
    expect(pc.lastDevice, 'Tablet');
    expect(pc.status.value, SyncState.synced);
    PositionSync.deviceClass = 'Unknown computer';
    pc.schedule(later);
    await pc.flush();
    expect((await tab.handoff(earlier, () => true))?.positionMs, 3300);
    expect(tab.lastDevice, isNull);
    pc.schedule(earlier);
    await pc.flush();
    tab.schedule(start);
    await tab.flush();
    expect(tab.status.value, SyncState.conflict);
    expect(await tab.handoff(later, () => true), isNull);
  });
}
