import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/details_store.dart';
import 'package:audiosubs_reader/download_info.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/offline_library.dart';
import 'package:audiosubs_reader/offline_rules.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/shelf_catalog.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'offline_library_test.dart' show example;
import 'server_fixtures.dart';

ShelfItem volume(
  String id,
  double n, {
  String author = 'Alex',
  String series = 'River',
}) {
  final book = ShelfItem(
    local: ReaderBook.fromJson(
      serverManifest(id: id, title: id, author: author),
      '.',
    ),
  );
  book.record = ShelfRecord(
    value: BookDetails(series: series, number: n, narrator: 'Taylor'),
  );
  return book;
}

void main() {
  test('series, people, decimal numbering and missing or repeated volumes', () {
    final shelf = UnifiedShelf(BookLibrary(Directory('.')));
    final a = volume('first', 1),
        b = volume('middle', 1.5, series: 'RIVER', author: 'alex'),
        c = volume('last', 3);
    shelf.items = [c, b, a];
    a.progress = const ReadingProgress(positionMs: 1000);
    final group = catalog(shelf, BrowseKind.series).single;
    expect(group.books, [a, b, c]);
    expect(group.remaining, 11000);
    expect(group.sequenceHint, contains('Volume 2'));
    expect(group.resume(shelf), a);
    expect(catalog(shelf, BrowseKind.author).single.books, [a, b, c]);
    expect(catalog(shelf, BrowseKind.narrator).single.books, [a, b, c]);
    a.planRecord = a.planRecord.edit(a.plan.mark(ReadingStatus.finished));
    expect(group.resume(shelf), b);
    shelf.items.add(volume('another', 1.5));
    final disputed = catalog(shelf, BrowseKind.series).single;
    expect(disputed.sequenceHint, contains('Repeated'));
    expect(disputed.resume(shelf), isNull);
    c.durations = null;
    expect(group.remaining, isNull);
  });
  test(
    'smart collections follow progress, dates, ratings and known durations',
    () async {
      final tmp = await Directory.systemTemp.createTemp('shelves-');
      addTearDown(() => tmp.delete(recursive: true));
      final now = DateTime(2026, 8, 20);
      final library = BookLibrary(Directory('${tmp.path}/books'));
      final shelf = UnifiedShelf(library);
      final a = volume('first', 1),
          b = volume('next', 2),
          c = volume('other', 1, series: 'Elsewhere');
      shelf.items = [a, b, c];
      await ShelfDates(library.root).observe(shelf.items, now: now);
      a.progress = const ReadingProgress(positionMs: 2000);
      b.planRecord = b.planRecord.edit(b.plan.mark(ReadingStatus.want).rate(4));
      c.durations = null;
      List<ShelfItem> matches(SmartShelf rule) => catalog(
        shelf,
        BrowseKind.smart,
        now: now,
      ).singleWhere((g) => g.smart == rule).books;
      expect(matches(SmartShelf.continuing), [a]);
      expect(matches(SmartShelf.want), [b]);
      expect(matches(SmartShelf.rated), [b]);
      expect(matches(SmartShelf.short), unorderedEquals([a, b]));
      expect(matches(SmartShelf.recent), hasLength(3));
      expect(matches(SmartShelf.offline), hasLength(3));
      expect(matches(SmartShelf.unfinished), [a, b]);
      a.planRecord = a.planRecord.edit(
        a.plan.mark(ReadingStatus.finished, now: now),
      );
      expect(matches(SmartShelf.unfinished), [b]);
      expect(matches(SmartShelf.finished), [a]);
      expect(matches(SmartShelf.continuing), isEmpty);
      final reloaded = volume('next', 2);
      await ShelfDates(library.root)
          .observe([reloaded], now: now.add(const Duration(days: 38)));
      expect(reloaded.addedAt, b.addedAt);
      expect(
        catalog(
          shelf,
          BrowseKind.smart,
          now: now.add(const Duration(days: 32)),
        ).singleWhere((g) => g.smart == SmartShelf.recent).books,
        isEmpty,
      );
    },
  );
  test(
    'queue priority, series fallback and already installed window members',
    () {
      final shelf = UnifiedShelf(BookLibrary(Directory('.')));
      final a = volume('first', 1),
          b = volume('next', 2),
          c = volume('last', 3);
      shelf.items = [c, b, a];
      const rules = OfflineRules(ahead: 2);
      expect(rules.window(shelf, a), [b, c]);
      expect(rules.targets(shelf, a, smart: true), isEmpty);
      c.planRecord = c.planRecord.edit(c.plan.place(1));
      expect(rules.window(shelf, a), [c]);
      b.planRecord = b.planRecord.edit(b.plan.mark(ReadingStatus.hold));
      c.planRecord = c.planRecord.edit(c.plan.place(null));
      expect(rules.window(shelf, a), isEmpty);
    },
  );
  test(
    'device settings survive restart, protect originals and enforce disk limit',
    () async {
      final root = await Directory.systemTemp.createTemp('devices-');
      addTearDown(() => root.delete(recursive: true));
      final (server, remote, shelf) = await example(root);
      addTearDown(server.stop);
      addTearDown(remote.close);
      final library = remote.library;
      final device = DeviceStorage(library);
      await device.load();
      expect(device.rules.cleanupDays, 0);
      final b = shelf.items.first;
      final id = downloadId(b);
      final settings = const OfflineRules(
        ahead: 3,
        limitMB: 512,
        cleanupDays: 7,
      ).toggle(id);
      await device.save(settings);
      final again = DeviceStorage(library);
      await again.load();
      expect(again.rules.pinned(b), isTrue);
      expect(again.rules.targets(shelf, null, smart: false), [b]);
      expect(again.rules.ahead, 3);
      expect(await DownloadInfo.fits(library.root, 512 * 1048576 + 1), isFalse);
      await library.importPackage('${root.path}/source/${b.id}.abook');
      final src = b.source!;
      await remote.downloadBook(src.server, src.entry);
      await shelf.refresh(remote, await library.books(), () {});
      final original = shelf.items.singleWhere((item) => item.local != null);
      expect(
        await DownloadInfo.matches(Directory(original.local!.directory), id),
        isFalse,
      );
      await device.save(settings.toggle(id));
      expect(await device.release(original, () => true), isFalse);
      expect(await library.books(), hasLength(1));
      final forged = await serverPackage(root, extraPath: DownloadInfo.marker);
      await expectLater(
        library.importPackage(forged.path),
        throwsFormatException,
      );
    },
  );
  test(
    'only a verified, unchanged, idle and synced download can expire',
    () async {
      final root = await Directory.systemTemp.createTemp('managed-');
      addTearDown(() => root.delete(recursive: true));
      final (server, remote, shelf) = await example(root);
      addTearDown(server.stop);
      addTearDown(remote.close);
      final library = remote.library;
      final device = DeviceStorage(library);
      final time = DateTime.now();
      const policy = OfflineRules(cleanupDays: 7);
      await device.save(policy);
      final src = shelf.items.first.source!;
      final saved = await remote.downloadBook(src.server, src.entry);
      await library.savePosition(
        saved.id,
        const ReadingProgress(positionMs: 1234),
      );
      await shelf.refresh(remote, await library.books(), () {});
      var b = shelf.items.singleWhere((i) => i.id == saved.id);
      await shelf.changePlan(
        b,
        (p) => p.mark(
          ReadingStatus.finished,
          now: time.subtract(const Duration(days: 8)),
        ),
      );
      await shelf.refresh(remote, await library.books(), () {});
      b = shelf.items.singleWhere((i) => i.id == saved.id);
      expect(policy.expired(b, time), isTrue);
      expect(
        policy.expired(b, time.subtract(const Duration(days: 2))),
        isFalse,
      );
      expect(
        (await StorageSnapshot.scan(library, shelf.items)).managed,
        contains(b.key),
      );
      expect(await device.release(b, () => false), isFalse);
      await device.save(policy.toggle(downloadId(b)));
      expect(await device.release(b, () => true), isFalse);
      await device.save(policy);
      b.status = SyncState.conflict;
      expect(await device.release(b, () => true), isFalse);
      b.status = SyncState.synced;
      final extra = await File('${saved.directory}/unmanaged.txt')
          .writeAsString('local addition');
      expect(await device.release(b, () => true), isFalse);
      await extra.delete();
      await remote.saveEbook(src.server, src.entry, local: saved);
      expect(await device.release(b, () => true), isTrue);
      expect(remote.hasEbook(src.server, src.entry), isTrue);
      final ebook = await remote.openBook(src.server, src.entry);
      expect(ebook.blocks.first.text, saved.blocks.first.text);
      final http = HttpClient();
      try {
        final response = await (await http.getUrl(
          ebook.mediaUris[ebook.tracks.first.path]!,
        )).close();
        expect(response.statusCode, 200);
        await response.drain<void>();
      } finally {
        http.close(force: true);
        await remote.releasePlayback(ebook);
      }
      expect(await library.books(), isEmpty);
      expect((await library.savedPosition(saved.id)).positionMs, 1234);
      await shelf.refresh(remote, [], () {});
      expect(shelf.items.singleWhere((i) => i.id == saved.id).finished, isTrue);
    },
  );
  test(
    'pinned series include new volumes and recheck policy between transfers',
    () async {
      final root = await Directory.systemTemp.createTemp('pinned-');
      addTearDown(() => root.delete(recursive: true));
      final (server, remote, shelf) = await example(root);
      addTearDown(server.stop);
      addTearDown(remote.close);
      final rules = const OfflineRules().toggle(
        OfflineRules.groupId('Series', 'River'),
        group: true,
      );
      for (final (i, b) in shelf.items.indexed) {
        b.record = ShelfRecord(
          value: BookDetails(
            series: 'river',
            number: i.toDouble(),
            collections: const ['Trip'],
          ),
        );
      }
      expect(rules.targets(shelf, null, smart: false), hasLength(3));
      expect(
        const OfflineRules(groups: {'Collection/trip'})
            .targets(shelf, null, smart: false),
        hasLength(3),
      );
      final queue = OfflineQueue(remote, shelf.items);
      addTearDown(queue.dispose);
      queue.toggle(rules.targets(shelf, null, smart: false), true);
      var allowed = 0;
      await queue.run(allowAutomatic: (_) async => allowed++ == 0);
      expect(queue.finished, 1);
      expect(queue.selected, isEmpty);
      expect(await remote.library.books(), hasLength(1));
    },
  );
  test('palettes and cover density round trip', () {
    for (final palette in ReadingPalette.values) {
      final p = ReaderPreferences(palette: palette, compactCovers: true);
      final copy = ReaderPreferences.fromJson(p.toJson());
      expect(copy.palette, palette);
      expect(copy.compactCovers, isTrue);
      for (final mode in Brightness.values) {
        final scheme = copy.theme(mode).colorScheme;
        expect(scheme.brightness, mode);
        if (palette == ReadingPalette.oled && mode == Brightness.dark) {
          expect(scheme.surface, Colors.black);
        }
      }
    }
  });
}
