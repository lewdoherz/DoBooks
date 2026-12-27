import 'dart:io';
import 'dart:convert';

import 'package:audiosubs_reader/annotations.dart';
import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/backup.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test(
    'Merging does not resurrect deleted notes or discard a competing edit',
    () {
      const old = Passage(track: 0, ms: 2000, note: 'first');
      final id = 'a' * 43;
      final data = const Annotations.empty().change(id, old);
      final changed = data.change('b' * 43, old.withNote('phone'), replace: id);
      final other = data.change('c' * 43, old.withNote('desk'), replace: id);
      final merged = changed.merge(other).merge(data);
      expect(merged.records[id], isNull);
      expect(
        merged.records.values.whereType<Passage>().map((e) => e.note),
        unorderedEquals(['phone', 'desk']),
      );
      expect(
        () => Annotations.parse({
          'items': {
            id: {'track': 0, 'ms': 0, 'block': 'p', 'start': 4, 'end': 3},
          },
        }),
        throwsFormatException,
      );
      expect(
        () => Annotations.parse({
          'items': {
            id: {'track': 0, 'ms': 0, 'note': 'x' * 4001},
          },
        }),
        throwsFormatException,
      );
    },
  );
  test('Passages follow the edition across a stream, download, offline restart and portable backup', () async {
    final temp = await Directory.systemTemp.createTemp('passages-');
    addTearDown(() => temp.delete(recursive: true));
    final source = await Directory('${temp.path}/served').create();
    await serverPackage(source);
    Future<LibraryServer> start(int port) async {
      final server = await LibraryServer.start(
        LibraryServerOptions(
          libraryDirectory: source,
          configurationDirectory: Directory('${temp.path}/cfg'),
          syncProgress: true,
          port: port,
        ),
      );
      addTearDown(server.stop);
      return server;
    }

    final server = await start(0);
    final port = server.port;
    Future<(BookLibrary, ReaderBook, SyncSource)> device(
      String id,
      bool local,
    ) async {
      final lib = BookLibrary(
        await Directory('${temp.path}/$id/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 30,
      );
      final r = await RemoteLibrary.open(lib);
      addTearDown(r.close);
      final cfg = await r.pair(
        name: id,
        baseUrl: 'http://127.0.0.1:$port',
        code: server.generatePairingCode().code,
        allowHttp: true,
      );
      final entry = (await r.refresh(cfg)).single;
      expect(entry.passages, true);
      final book = local
          ? await r.downloadBook(cfg, entry)
          : await r.openBook(cfg, entry);
      return (lib, book, (server: cfg, entry: entry));
    }

    final (a, stream, src) = await device('a', false);
    final (b, book, other) = await device('b', true);
    final first = await PassageStore.open(a, stream, src);
    final second = await PassageStore.open(b, book, other);
    await first.saveSelection([
      const Passage(
        track: 0,
        ms: 1100,
        block: 'p1',
        start: 0,
        end: 5,
        note: 'on the PC',
      ),
    ], color: PassageInk.violet);
    await first.sync();
    expect(first.status, PassageStatus.connected);
    await second.sync();
    expect(second.highlights('p1').single.note, 'on the PC');
    expect(second.ink(second.highlights('p1').single), PassageInk.violet);
    final mark = second.entries.single.key;
    await server.stop();
    await second.save(const Passage(track: 0, ms: 2900, note: 'offline'));
    await second.sync();
    expect(second.status, PassageStatus.pending);
    await second.close();
    await start(port);
    await first.remove(mark);
    await first.sync();
    final reopened = await PassageStore.open(b, book, other);
    expect(reopened.entries.length, 2);
    await reopened.sync();
    expect(reopened.entries.single.value.note, 'offline');
    await first.sync();
    expect(first.entries.single.value.ms, 2900);
    await first.close();
    await reopened.close();
    final backup = await ReadingBackup.capture(
      b,
      [book],
      const ReaderPreferences(
        palette: ReadingPalette.ocean,
        timing: DisplayTiming(deviceMs: 125, books: {'edition': 50}),
      ),
    );
    final bytes = backup.encode();
    expect(utf8.decode(bytes), isNot(contains('displayTiming')));
    expect(utf8.decode(bytes), isNot(contains(other.server.token)));
    final decoded = await ReadingBackup.read(Stream.value(bytes));
    final restored = BookLibrary(
      await Directory('${temp.path}/restored/books').create(recursive: true),
    );
    final appearance = await AppearanceController.load(
      File('${temp.path}/restored/look.json'),
    );
    addTearDown(appearance.dispose);
    const localClock = DisplayTiming(deviceMs: -75, books: {'edition': 25});
    await appearance.update(appearance.value.copyWith(timing: localClock));
    await decoded.restore(restored, [], appearance);
    final savedSettings = await AppearanceController.load(
      File('${temp.path}/restored/look.json'),
    );
    addTearDown(savedSettings.dispose);
    expect(savedSettings.value.timing.deviceMs, -75);
    expect(savedSettings.value.timing.forBook('edition'), 25);
    final local = await PassageStore.open(restored, book, null);
    expect(local.entries.single.value.note, 'offline');
    expect(appearance.value.palette, ReadingPalette.ocean);
    await local.close();
    await File('${book.directory}/book.json')
        .writeAsString(' ', mode: FileMode.append);
    final changedEdition = await PassageStore.open(restored, book, null);
    expect(changedEdition.entries, isEmpty);
    await changedEdition.close();
  }, timeout: const Timeout(Duration(minutes: 1)));
}
