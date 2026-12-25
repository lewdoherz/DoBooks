import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('Stream and offline copy share progress, resolve competing edits, retain speed and resume after restart', () async {
    final root = await Directory.systemTemp.createTemp('reading-sync-');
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

    var server = await start(0);
    final port = server.port;
    Future<(BookLibrary, ReaderBook)> device(String id, bool offline) async {
      final lib = BookLibrary(
        await Directory('${root.path}/$id/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 30,
      );
      final remote = await RemoteLibrary.open(lib);
      addTearDown(remote.close);
      final config = await remote.pair(
        name: id,
        baseUrl: 'http://127.0.0.1:$port',
        code: server.generatePairingCode().code,
        allowHttp: true,
      );
      final entry = (await remote.refresh(config)).single;
      expect(entry.syncManifest, isNotNull);
      if (offline) {
        await remote.downloadBook(config, entry);
        await remote.close();
        return (lib, (await lib.books()).single);
      }
      return (lib, await remote.openBook(config, entry));
    }

    final (pc, stream) = await device('pc', false);
    final (phone, local) = await device('phone', true);
    expect(stream.isRemote, true);
    expect(local.isRemote, false);
    var choices = 0;
    Future<ReadingSync> open(
      BookLibrary lib,
      ReaderBook book, {
      bool here = false,
    }) async {
      final sync = (await ReadingSync.find(lib, book))!;
      await sync.resolve(await lib.progress(book), (a, b) async {
        choices++;
        return here;
      });
      await sync.flush();
      return sync;
    }

    Future<void> save(ReadingSync sync, int ms, {double speed = 1}) async {
      final next = ReadingProgress(positionMs: ms, speed: speed);
      await sync.library.saveProgress(sync.book, next);
      sync.schedule(next);
      await sync.flush();
    }

    var desk = await open(pc, stream);
    await save(desk, 1900, speed: 1.75);
    expect(desk.status.value, SyncState.synced);
    var pocket = await open(phone, local);
    expect((await phone.progress(local)).positionMs, 1900);
    expect((await phone.progress(local)).speed, 1);
    await save(pocket, 800);
    desk = await open(pc, stream);
    expect((await pc.progress(stream)).positionMs, 800);
    expect((await pc.progress(stream)).speed, 1.75);
    expect(choices, 0);
    await server.stop();
    // While looking up passages the reader pins progress to this position.
    pocket = await open(phone, local);
    expect(pocket.status.value, SyncState.offline);
    server = await start(port);
    pocket.schedule(await phone.progress(local));
    await pocket.flush();
    expect(pocket.status.value, SyncState.synced);
    await server.stop();
    await save(pocket, 1500);
    expect(pocket.status.value, SyncState.offline);
    server = await start(port);
    pocket = await open(phone, local);
    expect(pocket.status.value, SyncState.synced);
    desk = await open(pc, stream);
    expect((await pc.progress(stream)).positionMs, 1500);
    await save(desk, 2300);
    await save(pocket, 3200);
    expect(pocket.status.value, SyncState.conflict);
    expect((await phone.progress(local)).positionMs, 3200);
    expect(choices, 0);
    pocket = await open(phone, local, here: true);
    expect(choices, 1);
    desk = await open(pc, stream);
    expect((await pc.progress(stream)).positionMs, 3200);
    await save(pocket, 555);
    await save(desk, 1600);
    expect(desk.status.value, SyncState.conflict);
    desk = await open(pc, stream);
    expect((await pc.progress(stream)).positionMs, 555);
    expect(choices, 2);
    await server.stop();
    pocket = await open(phone, local);
    expect(pocket.status.value, SyncState.offline);
    server = await start(port);
    await save(desk, 1234);
    pocket.schedule(await phone.progress(local));
    await pocket.flush();
    expect(pocket.status.value, SyncState.conflict);
    expect((await phone.progress(local)).positionMs, 555);
    desk = await open(pc, stream);
    expect((await pc.progress(stream)).positionMs, 1234);
    // Even with the same ID a different local manifest must not publish.
    await File('${local.directory}/book.json')
        .writeAsString(' ', mode: FileMode.append);
    expect(await ReadingSync.find(phone, local), isNull);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
