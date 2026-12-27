import 'package:audiosubs_reader/listening.dart';
import 'package:audiosubs_reader/backup.dart';
import 'package:audiosubs_reader/appearance.dart';

import 'dart:io';

import 'package:audiosubs_reader/annotations.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_search.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/notebook.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('Activity backup restores once on replacement, merges on same installation and skips a different active journal', () async {
    final dir = await Directory.systemTemp.createTemp('log-archive-');
    addTearDown(() => dir.delete(recursive: true));
    final lib = BookLibrary(await Directory('${dir.path}/books').create());
    final log = ListeningLog(lib.root);
    final key = listeningKey('ID'), now = DateTime(2026, 8, 14, 15);
    await log.load();
    log.add(key, 90000, now);
    log.addReading(key, 60000, now);
    log.addReading(key, 20000, now, along: true);
    final backup = await ReadingBackup.capture(
      lib,
      [],
      const ReaderPreferences(),
      log: log,
    );
    final decoded = await ReadingBackup.read(Stream.value(backup.encode()));
    final fresh = BookLibrary(
      await Directory('${dir.path}/replacement/books').create(recursive: true),
    );
    final prefs = await AppearanceController.load(File('${dir.path}/prefs'));
    addTearDown(prefs.dispose);
    await decoded.restore(fresh, [], prefs);
    await decoded.restore(fresh, [], prefs);
    final read = ListeningLog(fresh.root);
    await read.load();
    expect(read.activityDay(now, ActivityKind.combined), 150000);
    expect(read.activityDay(now, ActivityKind.reading), 80000);
    log.add(key, 10000, now);
    expect(await log.restoreHistory(decoded.history!), isTrue);
    expect(log.activityDay(now, ActivityKind.combined), 160000);
    final peer = ListeningLog(Directory('${dir.path}/peer/books'));
    await peer.load();
    peer.add(key, 10000, now);
    expect(await peer.restoreHistory(decoded.history!), isFalse);
    expect(peer.day(now), 10000);
    expect(
      () => ActivityArchive.parse({
        'device': decoded.history!.device,
        'days': {},
        'reading': {
          key: {
            '2026-08-14': [0, 90000, 0, 0],
          },
        },
      }),
      throwsFormatException,
    );
  });

  test('Text and audio bookmarks remain distinct across editing, restart, export, deletion and undo', () async {
    final dir = await Directory.systemTemp.createTemp('notebook-');
    addTearDown(() => dir.delete(recursive: true));
    final library = BookLibrary(await Directory('${dir.path}/books').create());
    final book = ReaderBook.fromJson(serverManifest(), dir.path);
    await File('${dir.path}/book.json').writeAsString('{}');
    final s = await PassageStore.open(library, book, null);
    final location = s.page(0, 6)!;
    await s.save(location, ebook: true);
    final id = s.entries.single.key;
    expect(PassageId.created(id), isNotNull);
    expect(PassageId.created('A' * 43), isNull);
    expect(PassageId.ebook(id), isTrue);
    expect(s.highlights('p1'), isEmpty);
    await s.save(location.withNote('Favourite #Road_Trip'), replace: id);
    expect(s.bookmarkAt(location), isNotNull);
    expect(PassageId.created(s.entries.single.key), PassageId.created(id));
    await s.save(const Passage(track: 0, ms: 0));
    await s.saveSelection([
      const Passage(track: 0, ms: 0, block: 'p1', start: 0, end: 5),
    ], color: PassageInk.rose);
    await s.close();
    final index = LibraryIndex(library, [ShelfItem(local: book)]);
    await index.load(() {});
    final edition = index.editions.single;
    final notes = edition.saved().toList();
    expect(notes.length, 3);
    final page = notes.singleWhere((e) => e.ebook);
    expect(
      page.matches(
        BookSearch.literal('World'),
        NoteKind.ebook,
        tag: 'road_trip',
      ),
      isTrue,
    );
    expect(page.matches(null, NoteKind.highlights), isFalse);
    expect(
      page.matches(
        null,
        NoteKind.notes,
        since: DateTime.now().add(const Duration(days: 1)),
      ),
      isFalse,
    );
    expect(page.timed, isFalse);
    final quote = notes.singleWhere(
      (e) => e.matches(null, NoteKind.highlights, color: PassageInk.rose),
    );
    expect(quote.timed, isTrue);
    expect(edition.search.snippet(quote.hit!).$2, 'Hello');
    expect(edition.store!.highlights('p1').length, 1);
    expect(
      notes.singleWhere((e) => e.matches(null, NoteKind.audio)).mark!.ms,
      0,
    );
    expect(exportNotebook([page], markdown: true), contains('> world.'));
    expect(
      exportNotebook([page], markdown: false),
      isNot(contains('Audio bookmark')),
    );
    await edition.store!.remove(page.id!);
    await edition.store!.save(page.mark!, restore: page.id);
    expect(edition.saved().singleWhere((e) => e.ebook).note, page.note);
    await index.close();
  });

  test('Search keeps identical excerpts separate by edition and can clear local history', () async {
    final root = await Directory.systemTemp.createTemp('discovery-');
    addTearDown(() => root.delete(recursive: true));
    final lib = BookLibrary(await Directory('${root.path}/books').create());
    await File('${root.path}/book.json').writeAsString('{}');
    final items = [
      for (final id in ['a', 'b'])
        ShelfItem(
          local: ReaderBook.fromJson(
            serverManifest(id: id, author: id),
            root.path,
          ),
        ),
    ];
    final idx = LibraryIndex(lib, items);
    await idx.load(() {});
    expect(idx.find('hello WORLD').length, 2);
    expect(idx.find('hello', author: 'a').single.item, items.first);
    expect(idx.find('world', book: items.last).single.timed, isFalse);
    for (final q in ['Hello', 'book', 'Hello']) {
      await idx.remember(q);
    }
    await idx.close();
    final other = LibraryIndex(lib, []);
    await other.load(() {});
    expect(other.history, ['Hello', 'book']);
    await other.remember(null);
    await other.close();
    expect(await File('${root.path}/discovery-history.json').exists(), isFalse);
  });

  test('VPS search coexists with streaming and makes bookmarks searchable offline on a second device', () async {
    final dir = await Directory.systemTemp.createTemp('index-server-');
    addTearDown(() => dir.delete(recursive: true));
    final source = await Directory('${dir.path}/served').create();
    await serverPackage(source);
    final server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: source,
        configurationDirectory: Directory('${dir.path}/cfg'),
        syncProgress: true,
        port: 0,
      ),
    );
    addTearDown(server.stop);
    Future<(BookLibrary, ShelfItem)> pair(String name) async {
      final lib = BookLibrary(
        await Directory('${dir.path}/$name/books').create(recursive: true),
      );
      final remote = await RemoteLibrary.open(lib);
      addTearDown(remote.close);
      final cfg = await remote.pair(
        name: name,
        baseUrl: 'http://127.0.0.1:${server.port}',
        code: server.generatePairingCode().code,
        allowHttp: true,
      );
      final entry = (await remote.refresh(cfg)).single;
      return (
        lib,
        ShelfItem(remote: remote, source: (server: cfg, entry: entry)),
      );
    }

    final (pc, item) = await pair('pc');
    final (tablet, copy) = await pair('tablet');
    final src = item.source!;
    final playing = await item.remote!.openBook(src.server, src.entry);
    final one = LibraryIndex(pc, [item]);
    await one.load(() {});
    expect(one.missed, isEmpty);
    expect(one.find('hello').single.item, item);
    final store = one.editions.single.store!;
    final page = store.page(0, 6)!;
    final id = await store.save(page, ebook: true, pin: true);
    final second = await store.save(
      page.withNote('Travel #map'),
      replace: id,
      star: true,
    );
    expect(PassageId.created(id), PassageId.created(second));
    await store.sync();
    expect(store.status, PassageStatus.connected);
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(
        playing.mediaUris['audio/one.mp3']!,
      )).close();
      expect(response.statusCode, 200);
      await response.drain<void>();
    } finally {
      client.close(force: true);
    }
    await one.close();
    await item.remote!.releasePlayback(playing);
    final two = LibraryIndex(tablet, [copy]);
    await two.load(() {});
    final mark = two.editions.single.saved().single;
    expect(mark.ebook, isTrue);
    expect(mark.matches(null, NoteKind.pinned), isTrue);
    expect(mark.matches(null, NoteKind.favorites), isTrue);
    expect(mark.note, 'Travel #map');
    await two.close();
    await server.stop();
    final offline = LibraryIndex(tablet, [copy]);
    await offline.load(() {});
    expect(offline.find('hello world').single.hit!.first, 0);
    expect(offline.editions.single.saved().single.note, 'Travel #map');
    expect(offline.editions.single.store!.status, PassageStatus.pending);
    expect(await copy.remote!.isDownloaded(copy.id), false);
    await offline.close();
    await copy.remote!.removeServer(copy.source!.server.id);
    expect(
      await tablet.root.parent
          .list(recursive: true)
          .any(
            (e) => e.path.contains(
              '${Platform.pathSeparator}index${Platform.pathSeparator}',
            ),
          ),
      isFalse,
    );
  });
}
