import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/backup.dart';
import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book_details.dart';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_media.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test(
    'two paired devices share order and status and reconcile offline edits',
    () async {
      final root = await Directory.systemTemp.createTemp('history-test-');
      addTearDown(() => root.delete(recursive: true));
      final books = await Directory('${root.path}/source').create();
      for (final id in ['one', 'two', 'three']) {
        await serverPackage(books, id: id, title: id, filename: '$id.abook');
      }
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
      Future<(RemoteLibrary, UnifiedShelf, ListeningLog)> pair(
        String id,
      ) async {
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

      final (r1, pc, _) = await pair('pc');
      final (r2, tab, _) = await pair('tablet');
      ShelfItem item(UnifiedShelf s, String id) =>
          s.items.singleWhere((i) => i.id == id);
      Future<void> refresh(UnifiedShelf shelf, RemoteLibrary remote) async {
        await shelf.refresh(remote, await remote.library.books(), () {});
      }

      for (final id in ['one', 'two', 'three']) {
        final b = item(pc, id);
        await pc.changePlan(b, (p) => p.mark(ReadingStatus.want));
        await pc.move(b, pc.queue.length);
      }
      await pc.move(item(pc, 'three'), 0);
      await refresh(pc, r1);
      final active = item(tab, 'one');
      active.progress = const ReadingProgress(positionMs: 1200);
      await tab.refreshPlans(r2);
      expect(identical(active, item(tab, 'one')), isTrue);
      expect(active.progress.positionMs, 1200);
      await refresh(tab, r2);
      expect(tab.queue.map((i) => i.id), ['three', 'one', 'two']);
      expect(tab.queue.first.plan.status, ReadingStatus.want);
      expect(item(tab, 'one').progress.positionMs, 0);
      const place = TextPlace(0, 6, percent: 50);
      final pcBook = item(pc, 'one');
      expect(pcBook.source!.entry.textPlaces, isTrue);
      await pc.saveTextPlace(pcBook, place, null);
      await refresh(pc, r1);
      await refresh(tab, r2);
      final reading = item(tab, 'one');
      expect(reading.plan.textPlace, place);
      expect(reading.planRecord.base.textSavedAt, greaterThan(0));
      expect(reading.planRecord.base.textDevice, isNotNull);
      expect(reading.progress.positionMs, 0);
      final client = RemoteTransport.client();
      addTearDown(() => client.close(force: true));
      final remoteSource = reading.source!;
      final route = [
        'v1',
        'books',
        reading.id,
        remoteSource.entry.revision,
        'plan',
      ];
      final oldClient = await RemoteTransport.json(
        client,
        remoteSource.server,
        route,
        body: VersionedPlan(
          reading.planRecord.base.version,
          reading.plan.atText(null).rate(2),
        ).toJson(),
        maximumBytes: 32768,
      );
      expect(VersionedPlan.parse(oldClient).value.textPlace, place);
      expect(
        VersionedPlan.parse(oldClient).textSavedAt,
        reading.planRecord.base.textSavedAt,
      );
      expect(oldClient['accepted'], true);
      await expectLater(
        RemoteTransport.json(
          client,
          remoteSource.server,
          route,
          body: VersionedPlan(
            oldClient['version'],
            reading.plan.atText(const TextPlace(99, 0)),
          ).toJson(),
          maximumBytes: 32768,
        ),
        throwsA(isA<RemoteLibraryException>()),
      );
      await refresh(pc, r1);
      await refresh(tab, r2);
      // Two independent readers choose different places offline. Neither
      // position can silently displace the other or move the audiobook.
      const onTablet = TextPlace(0, 2, percent: 16);
      const onDesktop = TextPlace(0, 4, percent: 33);
      await tab.saveTextPlace(item(tab, 'one'), onTablet, place);
      await pc.saveTextPlace(item(pc, 'one'), onDesktop, place);
      await refresh(pc, r1);
      await refresh(tab, r2);
      final competing = item(tab, 'one');
      expect(competing.plan.textPlace, onTablet);
      expect(competing.planRecord.conflict?.value.textPlace, onDesktop);
      await tab.changePlan(competing, (p) => p, keepHere: false);
      await tab.saveTextPlace(competing, place, onDesktop);
      await refresh(tab, r2);
      await refresh(pc, r1);
      expect(item(pc, 'one').plan.textPlace, place);
      expect(item(pc, 'one').progress.positionMs, 0);
      final src = item(tab, 'one').source!;
      await r2.downloadBook(src.server, src.entry);
      await refresh(tab, r2);
      expect(item(tab, 'one').queued, isTrue);
      await server.stop();
      await tab.changePlan(item(tab, 'one'), (p) => p.rate(5));
      await pc.move(item(pc, 'one'), 0);
      await pc.changePlan(item(pc, 'two'), (p) => p.mark(ReadingStatus.hold));
      await tab.changePlan(
        item(tab, 'two'),
        (p) => p.mark(ReadingStatus.abandoned),
      );
      final offline = UnifiedShelf(r2.library);
      await offline.merge(await r2.library.books(), r2);
      expect(item(offline, 'one').plan.rating, 5);
      await startServer(port);
      await refresh(pc, r1);
      await refresh(offline, r2);
      expect(offline.queue.first.id, 'one');
      expect(item(offline, 'one').plan.rating, 5);
      expect(
        item(offline, 'two').planRecord.conflict?.value.status,
        ReadingStatus.hold,
      );
      await offline.changePlan(item(offline, 'two'), (p) => p, keepHere: false);
      await refresh(offline, r2);
      expect(item(offline, 'two').readingStatus, ReadingStatus.hold);
      await offline.changePlan(
        item(offline, 'one'),
        (p) => p.mark(ReadingStatus.finished),
      );
      await refresh(offline, r2);
      await refresh(pc, r1);
      expect(item(pc, 'one').finished, isTrue);
      expect(item(pc, 'one').queued, isFalse);
      expect(item(pc, 'one').plan.rating, 5);
      expect(item(pc, 'one').plan.textPlace, place);
      expect(item(pc, 'one').plan.completions, hasLength(1));
      expect(item(pc, 'one').progress.positionMs, 0);
      final backup = await ReadingBackup.capture(
        pc.library,
        [],
        const ReaderPreferences(),
      );
      final copy = await ReadingBackup.read(Stream.value(backup.encode()));
      expect(
        copy.plans.values.where((p) => p.status == ReadingStatus.finished),
        hasLength(1),
      );
      final restored = BookLibrary(
        await Directory('${root.path}/restored/books').create(recursive: true),
      );
      final look = await AppearanceController.load(
        File('${root.path}/prefs.json'),
      );
      addTearDown(look.dispose);
      await copy.restore(restored, [], look);
      final recaptured = await ReadingBackup.capture(restored, [], look.value);
      expect(
        recaptured.plans.values.singleWhere((p) => p.rating == 5).textPlace,
        place,
      );
      expect(
        recaptured.plans.values.singleWhere((p) => p.rating == 5).completions,
        hasLength(1),
      );
    },
  );

  test('manual queue takes priority over numbered volumes and avoids ambiguous next books', () {
    ShelfItem volume(String id, double number, {bool ambiguous = false}) {
      final b = ShelfItem(
        local: ReaderBook.fromJson(serverManifest(id: id), '.'),
        ambiguous: ambiguous,
      );
      b.record = b.record.edit(BookDetails(series: 'River', number: number));
      return b;
    }

    final shelf = UnifiedShelf(BookLibrary(Directory('.')));
    final first = volume('first', 1),
        short = volume('short', 1.5),
        second = volume('second', 2);
    shelf.items = [second, first, short];
    expect(shelf.following(first), short);
    second.planRecord = second.planRecord.edit(second.plan.place(0));
    expect(shelf.following(first), second);
    second.planRecord = second.planRecord.edit(
      second.plan.mark(ReadingStatus.finished),
    );
    shelf.items.add(volume('alternative', 1.5));
    expect(shelf.following(first), isNull);
  });

  test('status changes preserve history and reject invalid data', () {
    final first = const ReadingPlan().mark(ReadingStatus.finished);
    expect(first.mark(ReadingStatus.finished).completions, hasLength(1));
    expect(
      first
          .mark(ReadingStatus.reading)
          .mark(ReadingStatus.finished)
          .completions,
      hasLength(2),
    );
    for (final bad in [
      {'status': 'bad'},
      {'rank': 1.2},
      {'rating': 6},
      {
        'completions': [-1],
      },
    ]) {
      expect(() => ReadingPlan.parse(bad), throwsFormatException);
    }
  });
}
