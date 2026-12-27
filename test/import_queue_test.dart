import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/import_planner.dart';
import 'package:audiosubs_reader/import_queue.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/standalone.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp, sources;
  late BookLibrary library;
  late ImportQueue q;
  final additions = <String>[];
  late DateTime now;
  late File a, b;
  Future<File> track(String name) async {
    final file = File(p.join(sources.path, name));
    await file.parent.create(recursive: true);
    return file.writeAsBytes([
      for (int i = 0; i < 116; i++) ...[
        255,
        251,
        144,
        100,
        ...List<int>.filled(413, 0),
      ],
    ]);
  }

  Future<void> settle() async {
    for (var i = 0; i < 500 && q.working; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(q.working, isFalse);
  }

  Future<void> restart() async {
    q.dispose();
    q = ImportQueue(library, clock: () => now, onNewBook: additions.add);
    await q.load(automatic: false);
  }

  setUp(() async {
    additions.clear();
    now = DateTime.utc(2026);
    tmp = await Directory.systemTemp.createTemp('queue-');
    sources = await Directory(p.join(tmp.path, 'in')).create();
    library = BookLibrary(
      await Directory(p.join(tmp.path, 'app', 'books')).create(recursive: true),
      freeSpaceProvider: () async => 1 << 34,
    );
    q = ImportQueue(library, clock: () => now);
    await q.load(automatic: false);
    a = await track('Track 10.mp3');
    b = await track('Track 2.mp3');
  });
  tearDown(() async {
    await settle();
    q.dispose();
    await tmp.delete(recursive: true);
  });
  test('plans per album, disc and chapter without folding volume suffixes together', () {
    ImportFile f(String name) =>
        ImportFile(p.join(sources.path, name), 123, 456);
    final files = [
      'Novel/CD 2/Chapter 01.mp3',
      'Novel/CD 1/Chapter 10.mp3',
      'Novel/CD 1/Chapter 2.mp3',
      'Novel/Novel.epub',
      'Book 1.m4b',
      'Book 2.m4b',
      '1 - One.mp3',
      '2 - Two.mp3',
      'Prepared.abook',
      'Delta Chapter 04.mp3',
      'Delta Chapter 02.mp3',
    ].map(f).toList();
    final groups = planImports(files);
    expect(groups, hasLength(6));
    final pair = groups.singleWhere((g) => g.pair);
    expect(pair.files.map((f) => f.name), [
      'Novel.epub',
      'Chapter 2.mp3',
      'Chapter 10.mp3',
      'Chapter 01.mp3',
    ]);
    expect(groups.where((g) => g.review != null), hasLength(2));
    final album = planImports(
      [f('z.mp3'), f('b.mp3'), f('X.mp3')],
      tags: (s) => (
        album: 'B',
        artist: s.stem == 'X' ? 'Other' : 'A',
        track: s.stem == 'z' ? 1 : 2,
        disc: 1,
      ),
    );
    expect(album, hasLength(2));
    expect(
      album.firstWhere((g) => g.files.length == 2).files.first.name,
      'z.mp3',
    );
  });
  test('mixed selection survives pause and restart, isolates failures and detects copies', () async {
    final bad = await File(p.join(sources.path, 'bad.epub'))
        .writeAsString('broken');
    await File(p.join(sources.path, 'skip.txt')).create();
    await track('.cache/Track 01.mp3');
    await q.addPaths([sources.path, a.path]);
    expect(q.jobs, hasLength(2));
    expect(q.jobs.last.group.files.map((f) => f.name), [
      'Track 2.mp3',
      'Track 10.mp3',
    ]);
    await q.addPaths([a.path, b.path]);
    expect(q.jobs, hasLength(2));
    await q.setPaused(true);
    await q.approveReady();
    await restart();
    expect(q.paused, isTrue);
    expect(q.pending, 2);
    await q.setPaused(false);
    await settle();
    expect(q.jobs.first.status, ImportStatus.failed);
    expect(q.jobs.last.status, ImportStatus.done);
    expect((await library.books()).single.tracks, hasLength(2));
    await q.addPaths([a.path, b.path]);
    await q.approveReady();
    await settle();
    expect(q.jobs.last.duplicate, isTrue);
    expect(additions, [(await library.books()).single.id]);
    expect(await library.books(), hasLength(1));
    await q.cancel(q.jobs.first);
    await q.clearFinished();
    await restart();
    expect(q.jobs, isEmpty);
    expect(await bad.exists(), isTrue);
  });
  test(
    'crash in running state safely replays, changed source cannot be committed',
    () async {
      await q.addPaths([a.path]);
      q.jobs.single.status = ImportStatus.running;
      await q.persist();
      await restart();
      await settle();
      expect(q.jobs.single.status, ImportStatus.done);
      await q.addPaths([b.path]);
      await b.writeAsString('changed');
      await q.approveReady();
      await settle();
      expect(q.jobs.last.status, ImportStatus.failed);
      expect(q.jobs.last.error, contains('changed'));
      await q.addPaths([b.path]);
      expect(q.jobs.last.status, ImportStatus.review);
    },
  );
  test('watched folders wait for quiet, notice later tracks and never delete originals', () async {
    await q.watch(sources.path);
    expect(q.jobs, isEmpty);
    now = now.add(const Duration(seconds: 18));
    await track('Track 3.mp3');
    await q.scanWatched();
    expect(q.jobs, isEmpty);
    now = now.add(const Duration(seconds: 18));
    await q.scanWatched();
    await settle();
    expect(q.jobs.single.status, ImportStatus.done);
    await q.clearFinished();
    await restart();
    await q.scanWatched();
    now = now.add(const Duration(seconds: 18));
    await q.scanWatched();
    expect(q.jobs, isEmpty);
    await track('Track 4.mp3');
    await q.scanWatched();
    now = now.add(const Duration(seconds: 18));
    await q.scanWatched();
    expect(q.jobs.single.status, ImportStatus.review);
    expect(q.jobs.single.group.files, hasLength(4));
    await q.forget(q.folders.single);
    expect(q.folders, isEmpty);
    expect(await a.exists(), isTrue);
    expect(await library.books(), hasLength(1));
  }, skip: !Platform.isWindows);
  test(
    'stage provider files, split a pair, regroup tracks and cancel one book',
    () async {
      final ebook = await File(p.join(sources.path, 'Dune.epub'))
          .writeAsString('fixture');
      final audio = await track('Dune.m4b');
      await q.addDocuments(
        [ebook, audio, a, b].map((f) => BookInput.drop(f.path)).toList(),
      );
      final pair = q.jobs.firstWhere((j) => j.group.pair);
      expect(pair.editable, isTrue);
      await q.split(pair);
      final group = q.jobs.singleWhere((j) => j.group.files.length > 1);
      await q.split(group);
      final tracks = q.jobs
          .where((j) => j.group.title.startsWith('Track'))
          .toList();
      await q.combine(tracks, tracks.map((j) => j.group.files.single).toList());
      for (final j in q.jobs.where((j) => j.group.files.length == 1)) {
        await q.cancel(j);
      }
      await a.delete();
      await restart();
      await q.approveReady();
      await settle();
      expect(q.count(ImportStatus.cancelled), 2);
      expect(q.count(ImportStatus.done), 1);
      expect(await audio.exists(), isTrue);
    },
  );
  test('corrupt state is never overwritten by an empty queue', () async {
    await q.setPaused(true);
    final state = File(
      p.join(library.root.parent.path, 'imports', 'queue.json'),
    );
    await state.writeAsString(jsonEncode({'version': 4}));
    await restart();
    expect(q.available, isFalse);
    expect(q.storageError, isNotNull);
    await q.persist();
    expect(jsonDecode(await state.readAsString())['version'], 4);
  });
  test(
    'direct drop suggests a pair and rejects changed inputs before publication',
    () async {
      final text = await File(p.join(sources.path, 'Story.epub'))
          .writeAsString('demo');
      await q.addPaths([a.path, b.path, text.path]);
      expect(q.jobs.single.group.pair, isTrue);
      await q.approveReady();
      await settle();
      expect(q.jobs.single.status, ImportStatus.review);
      await expectLater(
        importStandalone(
          library,
          [BookInput.drop(a.path)],
          beforeInstall: () async {
            throw const FileSystemException('file changed during import');
          },
        ),
        throwsA(anything),
      );
      expect(await library.books(), isEmpty);
      expect(await library.root.list().toList(), isEmpty);
    },
  );
  test('cancelling an active import preserves its source and a retry can recover after storage is available', () async {
    var free = false;
    q.dispose();
    library = BookLibrary(
      library.root,
      freeSpaceProvider: () async => free ? 1 << 34 : 0,
    );
    q = ImportQueue(library);
    await q.load(automatic: false);
    await q.addPaths([a.path]);
    await q.approveReady();
    await settle();
    expect(q.jobs.single.status, ImportStatus.failed);
    free = true;
    await q.approve(q.jobs.single);
    await settle();
    expect(q.jobs.single.status, ImportStatus.done);
    await q.addPaths([b.path]);
    await q.approveReady();
    expect(q.jobs.last.status, ImportStatus.running);
    await q.cancel(q.jobs.last);
    await settle();
    await restart();
    expect(q.jobs.last.status, ImportStatus.cancelled);
    expect(await library.books(), hasLength(1));
    expect(await b.exists(), isTrue);
  });
  test('an inaccessible watch retries and a selected private root cannot be watched', () async {
    await q.watch(library.root.path);
    expect(q.folders, isEmpty);
    final path = p.join(tmp.path, 'missing');
    await q.watch(path);
    expect(q.folderStatus[path], contains('Unavailable'));
    await Directory(path).create();
    await q.scanWatched();
    expect(q.folderStatus[path], contains('Waiting'));
  }, skip: !Platform.isWindows);
}
