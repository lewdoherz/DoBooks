import 'dart:io';

import 'package:archive/archive.dart';
import 'package:audiosubs_reader/timing_draft.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/correction_upgrade.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/transfer_queue.dart';
import 'package:audiosubs_reader/import_queue.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

class _FlakyCatalog implements RemoteLibrary {
  _FlakyCatalog(this.real);
  final RemoteLibrary real;
  int calls = 0;
  @override
  List<RemoteServerConfig> get servers => real.servers;
  @override
  Future<List<RemoteBookEntry>> refresh(
    RemoteServerConfig server, {
    bool Function()? current,
  }) async {
    calls++;
    if (calls == 1) {
      throw const RemoteLibraryException('network', 'Connection lost');
    }
    return real.refresh(server);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root, books, source;
  late BookLibrary library;
  late LibraryServer server;
  late RemoteLibrary remote;
  late TransferQueue queue;
  late RemoteServerConfig dest;
  late String key;
  Future<void> settle() async {
    for (int i = 0; i < 1000 && queue.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    expect(queue.busy, isFalse);
  }

  Future<void> restart() async {
    queue.dispose();
    queue = TransferQueue(library);
    await queue.attach(remote);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('publish-');
    books = await Directory('${root.path}/catalog').create();
    source = await Directory('${root.path}/source').create();
    library = BookLibrary(
      await Directory('${root.path}/client/books').create(recursive: true),
      freeSpaceProvider: () async => 1 << 34,
    );
    server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: books,
        configurationDirectory: Directory('${root.path}/server'),
        port: 0,
        allowUploads: true,
        syncProgress: true,
      ),
    );
    remote = await RemoteLibrary.open(library);
    dest = await remote.pair(
      name: 'Books',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    key = destinationKey(dest);
    queue = TransferQueue(library);
    await queue.attach(remote);
  });
  tearDown(() async {
    await settle();
    queue.dispose();
    await remote.close();
    await server.stop();
    await root.delete(recursive: true);
  });
  test('publish a correction then review on another device and sync its independent place and notebook', () async {
    final original = await library.importPackage(
      (await serverPackage(source)).path,
    );
    final draft = TimingDraft(original);
    await draft.open(library);
    draft.shift(0, 0, TimingScope.word, 125);
    final revised = await draft.install(library);
    final pc = UnifiedShelf(library);
    await pc.merge([original, revised], remote);
    await Editions(pc).link(pc.items.first, pc.items.last);
    await queue.enqueue(key, [original, revised]);
    await settle();
    expect(queue.failed, 0);
    await pc.refresh(remote, [original, revised], () {});
    final tabLib = BookLibrary(
      await Directory('${root.path}/tablet/books').create(recursive: true),
      freeSpaceProvider: () async => 1 << 34,
    );
    final tab = await RemoteLibrary.open(tabLib);
    addTearDown(tab.close);
    final connected = await tab.pair(
      name: 'Tablet',
      baseUrl: dest.baseUrl,
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    for (final entry in await tab.refresh(connected)) {
      await tab.downloadBook(connected, entry);
    }
    final tablet = UnifiedShelf(tabLib);
    await tablet.refresh(tab, await tabLib.books(), () {});
    final model = Editions(tablet);
    final a = tablet.items.firstWhere((i) => i.id == original.id);
    final b = tablet.items.firstWhere((i) => i.id == revised.id);
    expect(correctionOf(a, b), true);
    await tablet.changePlan(a, (p) => p.atText(const TextPlace(0, 1)));
    final marks = await PassageStore.open(tabLib, a.local!, a.source);
    await marks.save(marks.page(0, 1)!.withNote('On the tablet'), ebook: true);
    await marks.sync();
    await marks.close();
    final review = await CorrectionUpgrade.review(model, a, b);
    expect(review.passages, hasLength(1));
    await review.apply(read: true, listen: false, notebook: true);
    await tablet.refresh(tab, await tabLib.books(), () {});
    await pc.refresh(remote, [original, revised], () {});
    final target = pc.items.firstWhere((i) => i.id == revised.id);
    expect(target.plan.textPlace, const TextPlace(0, 1));
    final synced = await PassageStore.open(library, revised, target.source);
    await synced.sync();
    expect(synced.entries.single.value.note, 'On the tablet');
    await synced.close();
  });

  test('prepared books publish serially after restart with no original, preserving manifest and omitting private files', () async {
    for (final id in ['first', 'second']) {
      final package = await serverPackage(
        source,
        id: id,
        filename: '$id.abook',
      );
      final book = await library.importPackage(package.path);
      await File(book.resolve('progress.json')).writeAsString('private');
      await package.delete();
    }
    final installed = await library.books();
    await queue.setPaused(true);
    expect(await queue.enqueue(key, installed), 2);
    expect(await queue.enqueue(key, installed), 0);
    final state = File('${root.path}/client/transfers/uploads.json');
    expect(await state.readAsString(), isNot(contains(dest.token)));
    await restart();
    expect(queue.paused, isTrue);
    expect(queue.outstanding, 2);
    await queue.setPaused(false);
    await settle();
    expect(queue.failed, 0, reason: queue.jobs.first.error);
    expect(remote.cachedBooks(dest.id), hasLength(2));
    for (final entry in remote.cachedBooks(dest.id)) {
      expect(
        entry.syncManifest,
        await RemoteLibrary.manifestHash(
          installed.singleWhere((b) => b.id == entry.id),
        ),
      );
      final zip = File(
        '${server.privateDirectory.path}/uploads/${entry.revision}.abook',
      );
      expect(
        ZipDecoder()
            .decodeBytes(await zip.readAsBytes())
            .findFile('progress.json'),
        isNull,
      );
    }
    await queue.clear();
    await queue.enqueue(key, installed);
    await settle();
    expect(queue.jobs.every((j) => j.existed), isTrue);
    expect(
      await File('${root.path}/client/transfers/outgoing.abook').exists(),
      isFalse,
    );
  });
  test(
    'conflicts and unpaired destinations do not overwrite or redirect',
    () async {
      final local = await library.importPackage(
        (await serverPackage(source)).path,
      );
      await serverPackage(books, title: 'Second edition');
      await queue.enqueue(key, [local]);
      await settle();
      expect(queue.failed, 1);
      expect(queue.jobs.first.error, contains('edition'));
      expect(remote.cachedBooks(dest.id).single.title, 'Second edition');
      await remote.removeServer(dest.id);
      await queue.retry(queue.jobs.first);
      await settle();
      expect(queue.jobs.first.error, contains('paired'));
      await queue.cancel(queue.jobs.single);
      await restart();
      expect(queue.outstanding, 0);
    },
  );
  test('a watched folder can publish to an explicit pairing, later opting out leaves new books on device', () async {
    final q = ImportQueue(
      library,
      quiet: Duration.zero,
      publish: queue.enqueueInstalled,
    );
    addTearDown(q.dispose);
    await q.load(automatic: false);
    await q.watch(source.path);
    await q.setPublishing(source.path, key);
    await serverPackage(source);
    Future<void> scan() async {
      await q.scanWatched();
      await q.scanWatched();
      for (var i = 0; i < 500 && q.working; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await settle();
    }

    await scan();
    expect(q.jobs.first.status, ImportStatus.done);
    expect(remote.cachedBooks(dest.id), hasLength(1));
    await q.setPublishing(source.path, null);
    await serverPackage(source, id: 'other', filename: 'second.abook');
    await scan();
    expect(await library.books(), hasLength(2));
    expect(queue.jobs, hasLength(1));
  }, skip: !Platform.isWindows);
  test('interrupted delivery retries without the original package', () async {
    final q = ImportQueue(
      library,
      publish: (key, id) async {
        throw const FileSystemException('Full');
      },
    );
    await q.load(automatic: false);
    final file = await serverPackage(source);
    await q.addPaths([file.path]);
    await q.approveReady(destination: key);
    while (q.working) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(q.jobs.single.status, ImportStatus.failed);
    q.dispose();
    await file.delete();
    final next = ImportQueue(library, publish: queue.enqueueInstalled);
    addTearDown(next.dispose);
    await next.load(automatic: false);
    await next.approve(next.jobs.single);
    while (next.working) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await settle();
    expect(queue.jobs.single.state, UploadState.complete);
  });
  test('a paused client restarts on the confirmed chunk with the same package digest', () async {
    final b = await library.importPackage((await serverPackage(source)).path);
    await File(b.resolve(b.tracks.single.path))
        .writeAsBytes(List.filled(5 * 1024 * 1024, 0));
    var paused = false;
    void pause() {
      if (!paused && (remote.upload?.sent ?? 0) >= 4194304) {
        paused = true;
        queue.setPaused(true);
      }
    }

    remote.addListener(pause);
    await queue.enqueue(key, [b]);
    await settle();
    remote.removeListener(pause);
    expect(queue.paused, isTrue);
    expect(queue.jobs.single.state, UploadState.queued);
    await restart();
    final offsets = <int>[];
    remote.addListener(() {
      if (remote.upload?.phase == 'Uploading') offsets.add(remote.upload!.sent);
    });
    await Future<void>.delayed(const Duration(seconds: 2));
    await queue.setPaused(false);
    await settle();
    expect(offsets.first, 4194304);
    expect(queue.jobs.single.state, UploadState.complete);
  });
  test('automatic retry checks catalog after a transient failure without resending', () async {
    final book = await library.importPackage((await serverPackage(books)).path);
    queue.dispose();
    final unstable = _FlakyCatalog(remote);
    queue = TransferQueue(library, retryBase: const Duration(milliseconds: 20));
    await queue.attach(unstable);
    await queue.enqueue(key, [book]);
    for (int i = 0; i < 200 && queue.outstanding > 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(unstable.calls, 2);
    expect(queue.jobs.single.existed, isTrue);
    expect(queue.jobs.single.state, UploadState.complete);
  });
}
