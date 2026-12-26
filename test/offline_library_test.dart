import 'dart:async';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/listening_goal.dart';
import 'package:audiosubs_reader/offline_library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

Future<(LibraryServer, RemoteLibrary, UnifiedShelf)> example(
  Directory root,
) async {
  final src = await Directory('${root.path}/source').create();
  for (final id in ['first', 'second', 'third']) {
    await serverPackage(src, id: id, title: 'The $id', filename: '$id.abook');
  }
  final server = await LibraryServer.start(
    LibraryServerOptions(
      libraryDirectory: src,
      configurationDirectory: Directory('${root.path}/config'),
      port: 0,
      syncProgress: true,
    ),
  );
  final library = BookLibrary(
    await Directory('${root.path}/device/books').create(recursive: true),
    freeSpaceProvider: () async => 1 << 30,
  );
  final remote = await RemoteLibrary.open(library);
  await remote.pair(
    name: 'Offline test',
    baseUrl: 'http://127.0.0.1:${server.port}',
    code: server.generatePairingCode().code,
    allowHttp: true,
  );
  final shelf = UnifiedShelf(library);
  await shelf.refresh(remote, [], () {});
  return (server, remote, shelf);
}

class _LoopbackHttp extends HttpOverrides {}

void main() {
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = previous);
  });
  test('a stopped batch retains local copies and the remaining queue, then opens without a server', () async {
    final root = await Directory.systemTemp.createTemp('offline-books-');
    addTearDown(() => root.delete(recursive: true));
    final (server, remote, shelf) = await example(root);
    addTearDown(server.stop);
    addTearDown(remote.close);
    final queue = OfflineQueue(remote, shelf.items);
    addTearDown(queue.dispose);
    final first = shelf.items.first;
    queue.toggle(shelf.items, true);
    expect(queue.selected.length, 3);
    expect(queue.packageBytes, greaterThan(0));
    expect(queue.expandedBytes, greaterThan(0));
    void stopAfterFirst() {
      if (queue.finished == 1 && queue.running) queue.stop();
    }

    queue.addListener(stopAfterFirst);
    await queue.run();
    queue.removeListener(stopAfterFirst);
    expect(queue.finished, 1);
    expect(queue.error, isNull);
    expect(queue.selected.length, 2);
    final reopened = OfflineQueue(remote, shelf.items);
    await reopened.restore();
    expect(reopened.selected.map((b) => b.id), queue.selected.map((b) => b.id));
    reopened.dispose();
    expect((await remote.library.books()).single.id, first.id);
    await remote.library.saveProgress(
      (await remote.library.books()).single,
      const ReadingProgress(positionMs: 1100),
    );
    queue.toggle(shelf.items, true);
    expect(queue.selected.length, 2);
    await queue.run();
    expect(queue.error, isNull);
    expect(queue.selected, isEmpty);
    expect(queue.completed.length, 3);
    await server.stop();
    final local = BookLibrary(remote.library.root);
    final offline = await RemoteLibrary.open(local);
    addTearDown(offline.close);
    final restored = UnifiedShelf(local);
    await restored.merge(await local.books(), offline);
    expect(restored.items.length, 3);
    expect(restored.items.every((b) => b.local != null && b.canSync), isTrue);
    for (final book in restored.items) {
      final copy = book.local!;
      expect(await File(copy.resolve(copy.tracks.first.path)).exists(), isTrue);
    }
    expect((await local.savedPosition(first.id)).positionMs, 1100);
  });

  test(
    'a failure keeps outstanding titles selected and skips ambiguous entries',
    () async {
      final root = await Directory.systemTemp.createTemp('offline-retry-');
      addTearDown(() => root.delete(recursive: true));
      final (server, remote, shelf) = await example(root);
      addTearDown(server.stop);
      addTearDown(remote.close);
      final queue = OfflineQueue(remote, shelf.items);
      addTearDown(queue.dispose);
      final source = shelf.items.first.source;
      queue.toggle([
        ShelfItem(source: source, ambiguous: true),
        ShelfItem(source: source, differentEdition: true),
      ], true);
      expect(queue.selected, isEmpty);
      queue.toggle(shelf.items, true);
      await server.stop();
      await queue.run();
      expect(queue.error, isNotNull);
      expect(queue.selected.length, 3);
      expect(queue.running, isFalse);
    },
  );

  test('batch retries a transient network failure once and keeps the completed book', () async {
    final root = await Directory.systemTemp.createTemp('offline-reconnect-');
    addTearDown(() => root.delete(recursive: true));
    final (server, remote, shelf) = await example(root);
    addTearDown(remote.close);
    final port = server.port;
    await server.stop();
    var notified = 0;
    final queue = OfflineQueue(
      remote,
      shelf.items,
      onFinished: () => notified++,
    );
    addTearDown(queue.dispose);
    queue.toggle([shelf.items.first], true);
    final retry = Completer<void>();
    queue.addListener(() {
      if (queue.retrying && !retry.isCompleted) retry.complete();
    });
    final download = queue.run();
    await Future.any([retry.future, download])
        .timeout(const Duration(seconds: 15));
    expect(queue.retrying, isTrue, reason: queue.error);
    final restarted = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: Directory('${root.path}/source'),
        configurationDirectory: Directory('${root.path}/config'),
        port: port,
        syncProgress: true,
      ),
    );
    addTearDown(restarted.stop);
    await download;
    expect(notified, 1);
    expect(queue.error, isNull);
    expect(queue.finished, 1);
    expect(queue.retrying, isFalse);
    expect((await remote.library.books()).single.id, shelf.items.first.id);
  });

  testWidgets(
    'offline picker selects a collection or a series and shows totals at phone width',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('offline-ui-'),
      ))!;
      final remote = (await tester.runAsync(
        () => RemoteLibrary.open(BookLibrary(Directory('${root.path}/books'))),
      ))!;
      const config = RemoteServerConfig(
        id: 'demo',
        name: 'Shelf',
        baseUrl: 'https://example.test',
        token: 'unused',
        serverId: 'test',
        allowHttp: false,
      );
      final books = [
        for (final id in ['first', 'second', 'third'])
          ShelfItem(
            remote: remote,
            source: (
              server: config,
              entry: RemoteBookEntry(
                id: id,
                title: 'The $id',
                author: 'Test',
                revision: 'a' * 64,
                sha256: 'a' * 64,
                packageBytes: 65536,
                expandedBytes: 131072,
              ),
            ),
          ),
      ];
      try {
        for (final b in books) {
          b.record = ShelfRecord(
            value: BookDetails(
              collections: b.id == 'third' ? [] : ['Weekend'],
              series: b.id == 'third' ? 'North' : '',
            ),
          );
        }
        await tester.pumpWidget(
          MaterialApp(
            home: OfflineLibraryPage(books: books, remote: remote),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String value) async {
          await tester.tap(find.text(value).last);
          await tester.pumpAndSettle();
        }

        await tap('All books');
        await tap('Collection · Weekend');
        await tap('Select all');
        expect(find.text('Download 2 books'), findsOneWidget);
        expect(find.textContaining('installed'), findsOneWidget);
        await tap('Clear selection');
        await tap('Weekend');
        await tap('Series · North');
        await tap('Select all');
        expect(find.text('Download 1 book'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await remote.close();
          await root.delete(recursive: true);
        });
      }
    },
  );

  testWidgets(
    'goal editor validates minutes, offers presets and can turn a goal off',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('goal-ui-'),
      ))!;
      final log = ListeningLog(Directory('${root.path}/books'));
      await tester.runAsync(log.load);
      var saves = 0;
      log.onGoalChanged = () => saves++;
      Future<void> settleWrite(int count) async {
        for (var i = 0; i < 60 && saves < count; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(saves, count);
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: log,
                builder: (_, _) => GoalSummary(log),
              ),
            ),
          ),
        );
        await tester.tap(find.byTooltip('Set goal'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '1441');
        await tester.pump();
        expect(find.text('Choose 1 to 1440 minutes'), findsOneWidget);
        await tester.tap(find.text('30 min'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save goal'));
        await tester.pumpAndSettle();
        await settleWrite(1);
        await tester.pumpAndSettle();
        expect(log.goal, 30);
        await tester.tap(find.byTooltip('Edit goal'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Turn off goal'));
        await tester.pumpAndSettle();
        await settleWrite(2);
        await tester.pumpAndSettle();
        expect(log.goal, 0);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await root.delete(recursive: true);
        });
      }
    },
  );
}
