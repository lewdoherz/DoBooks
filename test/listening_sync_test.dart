import 'dart:io';
import 'dart:convert';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_media.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('two players merge local history, replay, offline goals and retries without double counting', () async {
    final root = await Directory.systemTemp.createTemp('history-test-');
    addTearDown(() => root.delete(recursive: true));
    final books = await Directory('${root.path}/source').create();
    await serverPackage(books);
    final config = Directory('${root.path}/config');
    Future<LibraryServer> start(int port) async {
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

    final server = await start(0);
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

    final (r1, s1, pc) = await pair('pc');
    final (r2, s2, tab) = await pair('tablet');
    final date = DateTime(2026, 10, 2, 12);
    final key = listeningKey(s1.items.single.id);
    // Upgrade an existing 0.16 journal.
    await pc.file.writeAsString(
      jsonEncode({
        'schema': 1,
        'days': {
          dayKey(date): {key: 60000},
        },
      }),
    );
    await pc.load();
    pc.add(listeningKey('private'), 5000, date);
    expect(r1.canSyncActivity(r1.servers.first), isTrue);
    pc.addReading(key, 90000, date);
    pc.addReading(key, 30000, date, along: true);
    expect(pc.recordPace(key, 160, 60000, date), isTrue);
    await pc.setTarget(ActivityKind.reading, 25);
    await pc.setTarget(ActivityKind.combined, 45);
    await pc.setGoal(5);
    await pc.sync(r1, s1.items);
    expect(pc.status, ListeningStatus.synced);
    await tab.sync(r2, s2.items);
    expect(tab.goal, 5);
    expect(tab.target(ActivityKind.reading), 25);
    expect(tab.target(ActivityKind.combined), 45);
    expect(tab.activityDay(date, ActivityKind.reading), 120000);
    expect(tab.activityDay(date, ActivityKind.combined), 150000);
    expect(tab.activity().wpm, 160);
    expect(tab.day(date), 60000);
    final src = s2.items.single.source!;
    await r2.downloadBook(src.server, src.entry);
    await s2.refresh(r2, await r2.library.books(), () {});
    expect(s2.items.single.canSync, isTrue);
    await server.stop();
    tab.add(key, 180000, date);
    tab.addReading(key, 30000, date);
    await tab.setTarget(ActivityKind.combined, 60);
    await tab.setGoal(6);
    await tab.sync(r2, s2.items);
    expect(tab.status, ListeningStatus.cached);
    final restarted = ListeningLog(r2.library.root);
    await restarted.load();
    expect(restarted.day(date), 240000);
    expect(restarted.goal, 6);
    expect(restarted.pendingGoal, isTrue);
    await start(port);
    pc.add(key, 120000, date);
    await Future.wait([pc.sync(r1, s1.items), restarted.sync(r2, s2.items)]);
    for (var i = 0; i < 3; i++) {
      await pc.sync(r1, s1.items);
      await restarted.sync(r2, s2.items);
    }
    expect(pc.day(date, key: key), 360000);
    expect(restarted.totals(), {key: 360000});
    expect(pc.goal, 6);
    expect(pc.target(ActivityKind.combined), 60);
    expect(restarted.activityDay(date, ActivityKind.combined), 480000);
    expect(pc.activity(key: key).text.reading, 150000);
    expect(pc.activity(key: key).forKind(ActivityKind.combined), 480000);
    await pc.setTarget(ActivityKind.reading, 40);
    await pc.sync(r1, s1.items);
    await restarted.setTarget(ActivityKind.reading, 15);
    await restarted.sync(r2, s2.items);
    expect(restarted.goalChangedElsewhere(ActivityKind.reading), isTrue);
    expect(restarted.target(ActivityKind.reading), 40);
    expect(pc.goalDays(date), 1);
    expect(restarted.pendingGoal, isFalse);
    await pc.setGoal(30);
    await pc.sync(r1, s1.items);
    await restarted.setGoal(12);
    await restarted.sync(r2, s2.items);
    expect(restarted.goalConflict, isTrue);
    expect(restarted.goal, 30);
    await restarted.setGoal(0);
    await restarted.sync(r2, s2.items);
    await pc.sync(r1, s1.items);
    expect(pc.goal, 0);
    expect(pc.day(date), 365000);
    final client = RemoteTransport.client();
    addTearDown(() => client.close(force: true));
    for (final bad in [
      {'device': 'bad', 'books': {}},
      {
        'device': remoteNonce(),
        'activity': 1,
        'books': {
          src.entry.id: {
            'revision': src.entry.revision,
            'days': {},
            'activity': {
              dayKey(date): [10, 500, 0, 0],
            },
          },
        },
      },
      {'device': remoteNonce(), 'goal': -1, 'version': 0, 'books': {}},
      {
        'device': remoteNonce(),
        'books': {
          src.entry.id: {
            'revision': src.entry.revision,
            'days': {'invalid': 1},
          },
        },
      },
      {
        'device': remoteNonce(),
        'books': {
          src.entry.id: {'revision': 'stale', 'days': {}},
        },
      },
    ]) {
      final response = await RemoteTransport.request(
        client,
        src.server,
        ['v1', 'listening'],
        method: 'POST',
        body: bad,
      );
      expect(response.statusCode, bad.toString().contains('stale') ? 409 : 400);
      await response.drain<void>();
    }
    final unauthorized = await RemoteTransport.request(
      client,
      src.server,
      ['v1', 'listening'],
      authenticated: false,
      method: 'POST',
      body: {},
    );
    expect(unauthorized.statusCode, 401);
    await unauthorized.drain<void>();
    await restarted.sync(r2, s2.items);
    expect(restarted.day(date), 360000);
  });
}
