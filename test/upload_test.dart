import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  late Directory books, root, config;
  late LibraryServer server;
  late RemoteLibrary app;
  late RemoteServerConfig remote;

  Future<void> start(
    bool enabled, {
    ServerIndexLimits limits = const ServerIndexLimits(),
  }) async {
    server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: books,
        configurationDirectory: config,
        port: 0,
        allowUploads: enabled,
        limits: limits,
        syncProgress: true,
      ),
    );
    addTearDown(server.stop);
    remote = await app.pair(
      name: 'Local',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    await app.refresh(remote);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dobooks-upload-');
    addTearDown(() => root.delete(recursive: true));
    books = await Directory('${root.path}/books').create();
    config = Directory('${root.path}/server');
    app = await RemoteLibrary.open(
      BookLibrary(
        await Directory('${root.path}/app/books').create(recursive: true),
      ),
    );
    addTearDown(app.close);
    await start(true);
  });

  test('old or incomplete server reports leave capacity unknown', () {
    expect(RemoteStorage.parse(null), isNull);
    expect(RemoteStorage.parse({'cacheBytes': -1}), isNull);
    expect(
      RemoteStorage.parse({'cacheBytes': 99, 'freeBytes': 'unknown'})!
          .freeBytes,
      isNull,
    );
    final report = RemoteStorage.parse({
      'cacheBytes': 234,
      'freeBytes': 678,
      'reserveBytes': 567,
    })!;
    expect(report.freeBytes, 678);
    expect(report.reserveBytes, 567);
  });

  test('publish validated package once, reopen after restart with uploads disabled', () async {
    final file = await serverPackage(root, storedAudio: true);
    Future<void> verifyStorage() async {
      final names = await server.privateDirectory
          .list(recursive: true)
          .where((e) => e is File)
          .map((e) => e.uri.pathSegments.last)
          .toList();
      expect(names.where((n) => n.endsWith('.abook')), hasLength(1));
      expect(names, isNot(contains('package.abook')));
      expect(names, isNot(contains('one.mp3')));
    }

    expect(app.canUpload(remote), isTrue);
    expect(app.storage(remote)!.cacheBytes, 0);
    expect(await app.uploadBook(remote, file), isTrue);
    expect(await app.uploadBook(remote, file), isFalse);
    await app.refresh(remote);
    expect(app.storage(remote)!.cacheBytes, greaterThan(0));
    final book = app.cachedBooks(remote.id).single;
    expect(book.id, 'lan-book');
    expect(book.syncManifest, isNotNull);
    expect(await books.list().isEmpty, isTrue);
    await verifyStorage();
    await server.stop();
    await start(false);
    await verifyStorage();
    expect(app.canUpload(remote), isFalse);
    expect(app.storage(remote), isNull);
    expect(app.cachedBooks(remote.id).single.revision, book.revision);
    await expectLater(
      app.uploadBook(remote, file),
      throwsA(isA<RemoteLibraryException>()),
    );
  });

  test(
    'malformed packages and colliding IDs cannot replace existing originals',
    () async {
      final old = await serverPackage(books);
      final before = await old.readAsBytes();
      final duplicate = await serverPackage(root, title: 'Different');
      final bad = await serverPackage(
        root,
        filename: 'bad.abook',
        id: 'bad',
        audio: false,
      );
      for (final f in [duplicate, bad]) {
        await expectLater(
          app.uploadBook(remote, f),
          throwsA(isA<RemoteLibraryException>()),
        );
      }
      expect((await app.refresh(remote)).single.title, 'LAN book');
      expect(await old.readAsBytes(), before);
      expect(
        await Directory('${server.privateDirectory.path}/uploads')
            .list()
            .isEmpty,
        isTrue,
      );
    },
  );

  test(
    'only the sending device can resume and a bad digest never publishes',
    () async {
      final file = await serverPackage(root);
      final data = await file.readAsBytes();
      final digest = sha256.convert(data).toString();
      final client = serverTestClient();
      addTearDown(() => client.close(force: true));
      final second = await wire(
        client,
        server.port,
        '/v1/pair',
        method: 'POST',
        body: {
          'deviceName': 'Other',
          'code': server.generatePairingCode().code,
        },
      );
      Future<int> send(
        String? token,
        String revision,
        int start,
        int end, {
        String method = 'PUT',
      }) async {
        final q = await client.openUrl(
          method,
          Uri.parse('http://127.0.0.1:${server.port}/v1/uploads/$revision'),
        );
        if (token != null) q.headers.set('authorization', 'Bearer $token');
        q.headers.set('x-dobooks-size', data.length);
        q.headers.set('x-dobooks-offset', start);
        q.contentLength = end - start;
        if (end > start) q.add(data.sublist(start, end));
        final r = await q.close();
        await r.drain<void>();
        return r.statusCode;
      }

      expect(await send(null, digest, 0, 33), 401);
      expect(await send(remote.token, digest, 0, 33), 200);
      expect(await send(second.json['token'], digest, 33, 60), 423);
      expect(await send(remote.token, digest, 0, 33), 409);
      expect(await send(remote.token, digest, 0, 0, method: 'POST'), 409);
      expect(await app.refresh(remote), isEmpty);
      final offsets = <int>[];
      app.addListener(() {
        if (app.upload != null) offsets.add(app.upload!.sent);
      });
      expect(await app.uploadBook(remote, file), isTrue);
      expect(offsets, contains(33));
      final wrong = '0' * 64;
      expect(await send(remote.token, wrong, 0, data.length), 200);
      expect(await send(remote.token, wrong, 0, 0, method: 'POST'), 422);
      expect((await app.refresh(remote)).length, 1);
    },
  );
  test(
    'large manifests share the catalog without crowding out uploads',
    () async {
      await server.stop();
      const limits = ServerIndexLimits(metadataBytes: 8192);
      await serverPackage(books, id: 'first', manifestPadding: 6000);
      await start(true, limits: limits);
      final file = await serverPackage(
        root,
        id: 'second',
        manifestPadding: 6000,
      );
      expect(await app.uploadBook(remote, file), isTrue);
      expect(app.cachedBooks(remote.id), hasLength(2));
      await server.stop();
      await start(true, limits: limits);
      expect(
        app.cachedBooks(remote.id).map((b) => b.id),
        unorderedEquals(['first', 'second']),
      );
    },
  );

  test(
    'full index reports capacity and keeps complete upload for retry',
    () async {
      await server.stop();
      final existing = await serverPackage(books, id: 'first');
      await start(true, limits: const ServerIndexLimits(metadataBytes: 2800));
      final file = await serverPackage(root, id: 'second');
      await expectLater(
        app.uploadBook(remote, file),
        throwsA(
          isA<RemoteLibraryException>().having(
            (e) => e.message,
            'reason',
            contains('index limit'),
          ),
        ),
      );
      expect((await app.refresh(remote)).single.id, 'first');
      final partial = File(
        '${server.privateDirectory.path}/uploads/.dobooks-partial',
      );
      expect(await partial.length(), await file.length());
      await existing.delete();
      final offsets = <int>[];
      app.addListener(() {
        if (app.upload?.phase == 'Uploading') offsets.add(app.upload!.sent);
      });
      expect(await app.uploadBook(remote, file), isTrue);
      expect(offsets.first, await file.length());
      expect(await partial.exists(), isFalse);
      expect(app.cachedBooks(remote.id).single.id, 'second');
    },
  );

  for (final expired in [false, true]) {
    test(
      'server restores only confirmed upload bytes after restart, expired=$expired',
      () async {
        final file = await serverPackage(root);
        final bytes = await file.readAsBytes();
        final digest = sha256.convert(bytes).toString();
        final client = serverTestClient();
        addTearDown(() => client.close(force: true));
        final configBefore = remote;
        final q = await client.putUrl(
          Uri.parse('http://127.0.0.1:${server.port}/v1/uploads/$digest'),
        );
        q.headers.set('authorization', 'Bearer ${remote.token}');
        q.headers.set('x-dobooks-size', bytes.length);
        q.headers.set('x-dobooks-offset', 0);
        q.contentLength = 37;
        q.add(bytes.take(37).toList());
        final r = await q.close();
        await r.drain<void>();
        expect(r.statusCode, 200);
        final dir = server.privateDirectory;
        await server.stop();
        final state = File('${dir.path}/uploads/.dobooks-resume.json');
        final checkpoint = await state.readAsString();
        expect(checkpoint, isNot(contains(remote.token)));
        if (expired) {
          final meta = jsonDecode(checkpoint);
          meta['updated'] = 0;
          await state.writeAsString(jsonEncode(meta));
        }
        await File('${dir.path}/uploads/.dobooks-partial')
            .writeAsBytes([5, 6, 7], mode: FileMode.append);
        await start(true);
        final old = RemoteServerConfig(
          id: configBefore.id,
          serverId: configBefore.serverId,
          token: configBefore.token,
          name: 'Old',
          baseUrl: remote.baseUrl,
          allowHttp: true,
        );
        await app.saveServer(old);
        await app.refresh(old);
        final offsets = <int>[];
        app.addListener(() {
          if (app.upload?.phase == 'Uploading') offsets.add(app.upload!.sent);
        });
        expect(await app.uploadBook(old, file), isTrue);
        expect(offsets.first, expired ? 0 : 37);
        expect(await state.exists(), isFalse);
      },
    );
  }
}
