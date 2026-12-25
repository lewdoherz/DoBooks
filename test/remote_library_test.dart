import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_test_support.dart';

Matcher failure(String code) => throwsA(
  isA<RemoteLibraryException>().having((error) => error.code, 'code', code),
);

void main() {
  late Directory temporary;
  late BookLibrary library;
  late RemoteLibrary remote;
  late RemoteFixture server;
  late RemoteServerConfig config;
  var available = 1 << 40;
  var freeChecks = 0;

  setUp(() async {
    available = 1 << 40;
    freeChecks = 0;
    temporary = await Directory.systemTemp.createTemp('remote-backend-');
    library = BookLibrary(
      await Directory('${temporary.path}/books').create(),
      freeSpaceProvider: () async {
        freeChecks++;
        return available;
      },
    );
    remote = await RemoteLibrary.open(library);
    server = RemoteFixture();
    await server.start();
    config = await remote.pair(
      name: 'Home',
      baseUrl: server.baseUrl,
      code: '123456',
      allowHttp: true,
    );
  });
  tearDown(() async {
    await remote.close();
    await server.close();
    await temporary.delete(recursive: true);
  });

  test(
    'new pairings identify DoBooks and retain custom library names',
    () async {
      expect(server.pairedDeviceName, 'DoBooks');
      await remote.close();
      remote = await RemoteLibrary.open(library);
      expect(remote.servers.single.name, 'Home');
      await remote.check(remote.servers.single);
      expect(server.pairRequests, 1);
    },
  );

  test(
    '401 is typed and contains neither bearer token nor server URL',
    () async {
      server.authorized = false;
      try {
        await remote.check(config);
        fail('Expected unauthorized error.');
      } on RemoteLibraryException catch (error) {
        expect(error.code, 'unauthorized');
        expect(error.toString(), isNot(contains(RemoteFixture.token)));
        expect(error.toString(), isNot(contains(server.baseUrl)));
      }
    },
  );

  test(
    'identity mismatch never sends credentials or a new pairing code',
    () async {
      final before = server.authorizedRequests;
      final paired = server.pairRequests;
      server.identity = 'replacement-instance';
      await expectLater(remote.check(config), failure('identity'));
      await expectLater(
        remote.pair(
          name: 'Edited',
          baseUrl: server.baseUrl,
          code: '123456',
          allowHttp: true,
          configId: config.id,
        ),
        failure('identity'),
      );
      expect(server.authorizedRequests, before);
      expect(server.pairRequests, paired);
      expect(remote.servers.single.serverId, config.serverId);
    },
  );

  test('pair response identity cannot replace the probed identity', () async {
    server.pairIdentity = 'different-instance';
    await expectLater(
      remote.pair(
        name: 'Other',
        baseUrl: server.baseUrl,
        code: '123456',
        allowHttp: true,
      ),
      failure('identity'),
    );
    expect(remote.servers, hasLength(1));
  });

  test('redirects are never followed with authentication', () async {
    final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    target.listen((request) async {
      requests++;
      await request.response.close();
    });
    addTearDown(() => target.close(force: true));
    server.redirectBooks = Uri.parse('http://127.0.0.1:${target.port}/steal');
    await expectLater(remote.check(config), failure('redirect'));
    expect(requests, 0);
  });

  test(
    'HTTP consent and bare-origin validation fail before connecting',
    () async {
      final before = server.infoRequests;
      for (final address in [
        '${server.baseUrl}/prefix',
        '${server.baseUrl}?secret=x',
        '${server.baseUrl}#fragment',
        'http://name:password@127.0.0.1:1234',
      ]) {
        await expectLater(
          remote.pair(
            name: 'Bad',
            baseUrl: address,
            code: '123456',
            allowHttp: true,
          ),
          failure('address'),
        );
      }
      await expectLater(
        remote.pair(
          name: 'Untrusted',
          baseUrl: server.baseUrl,
          code: '123456',
          allowHttp: false,
        ),
        failure('consent'),
      );
      expect(server.infoRequests, before);
    },
  );

  test(
    'catalog/config persistence is offline metadata, not an offline book',
    () async {
      final entries = await remote.refresh(config);
      expect(entries.single.id, server.entry.id);
      await remote.close();
      server.authorized = false;
      remote = await RemoteLibrary.open(library);
      expect(remote.servers.single.toJson(), config.toJson());
      expect(
        remote.cachedBooks(config.id).single.toJson(),
        server.entry.toJson(),
      );
      expect(await remote.isDownloaded(server.entry.id), isFalse);
      await expectLater(
        remote.openBook(config, server.entry),
        failure('unauthorized'),
      );
    },
  );

  test('conflicting IDs do not replace a previous valid catalog', () async {
    await remote.refresh(config);
    server.duplicateCatalog = true;
    await expectLater(remote.refresh(config), failure('protocol'));
    expect(remote.cachedBooks(config.id), hasLength(1));
  });

  test(
    'hostile manifest assets and catalog paths never open a bridge',
    () async {
      (server.manifest['tracks'] as List).first['path'] = '../outside.wav';
      await expectLater(
        remote.openBook(config, server.entry),
        failure('protocol'),
      );
      expect(server.assetRequests, 0);
      for (final path in [
        '../cover.png',
        '/absolute',
        r'a\b',
        'audio/CON',
        'audio/..',
      ]) {
        expect(
          () => RemoteBookEntry.fromJson({
            ...server.entry.toJson(),
            'coverPath': path,
          }),
          throwsA(isA<RemoteLibraryException>()),
        );
      }
    },
  );

  test('download verifies length/hash, imports images and formatting, then prefers local', () async {
    final book = await remote.downloadBook(config, server.entry);
    expect(book.isRemote, isFalse);
    expect(await remote.isDownloaded(book.id), isTrue);
    expect(
      await File(book.resolve('audio/track.wav')).readAsBytes(),
      server.audio,
    );
    expect(
      await File(book.resolve('images/cover.png')).readAsBytes(),
      server.image,
    );
    expect(book.blocks.first.text, 'Hello world.');
    expect(
      freeChecks,
      2,
    ); // package+expanded+reserve, then actual ZIP expansion.
    final requests = server.infoRequests;
    await library.saveProgress(
      book,
      const ReadingProgress(positionMs: 420, speed: 1.5),
    );
    server.authorized = false;
    expect(
      (await remote.openBook(config, server.entry)).directory,
      book.directory,
    );
    expect(
      (await remote.downloadBook(config, server.entry)).directory,
      book.directory,
    );
    expect(server.infoRequests, requests);
    await remote.removeServer(config.id);
    expect(await remote.isDownloaded(book.id), isTrue);
    expect((await library.progress(book)).positionMs, 420);
    await remote.removeDownload(book.id);
    expect(await remote.isDownloaded(book.id), isFalse);
    expect((await library.progress(book)).speed, 1.5);
  });

  test(
    'package plus expansion plus reserve is required before requesting package',
    () async {
      available =
          server.entry.packageBytes +
          server.entry.expandedBytes +
          importReserveBytes -
          1;
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('storage'),
      );
      expect(server.packageRequests, 0);
      expect(await library.books(), isEmpty);
      expect(remote.download, isNull);
    },
  );

  test(
    'actual free space is queried again after download before extraction',
    () async {
      library = BookLibrary(
        library.root,
        freeSpaceProvider: () async {
          freeChecks++;
          return freeChecks == 1 ? 1 << 40 : 0;
        },
      );
      await remote.close();
      remote = await RemoteLibrary.open(library);
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('storage'),
      );
      expect(freeChecks, 2);
      expect(await library.books(), isEmpty);
      expect(await library.root.list().toList(), isEmpty);
    },
  );

  test(
    'checksum mismatch and stale ETag never install any offline copy',
    () async {
      server.transmittedPackage = List.of(server.packageBytes)..[0] ^= 1;
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('integrity'),
      );
      expect(await remote.isDownloaded(server.entry.id), isFalse);
      expect(await library.root.list().toList(), isEmpty);
      server.transmittedPackage = null;
      server.packageEtag = '"stale"';
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('integrity'),
      );
      expect(await library.books(), isEmpty);
    },
  );

  for (final mode in ['resume', 'bad range', 'full replacement']) {
    test(
      'verified downloads after an interruption and restart: $mode',
      () async {
        server.rangePackages = server.truncatePackage = true;
        await expectLater(
          remote.downloadBook(config, server.entry),
          failure('network'),
        );
        final partials = Directory('${temporary.path}/remote-library/partials');
        final offset = server.entry.packageBytes ~/ 2;
        expect(await (await partials.list().single as File).length(), offset);
        expect(await library.books(), isEmpty);
        await remote.close();
        remote = await RemoteLibrary.open(library);
        server.truncatePackage = false;
        available = 0;
        await expectLater(
          remote.downloadBook(config, server.entry),
          failure('storage'),
        );
        available = 1 << 40;
        if (mode == 'bad range') {
          server.corruptRange = true;
          await expectLater(
            remote.downloadBook(config, server.entry),
            failure('integrity'),
          );
          expect(await library.books(), isEmpty);
        } else {
          server.rangePackages = mode == 'resume';
          expect(
            (await remote.downloadBook(config, server.entry)).id,
            server.entry.id,
          );
        }
        expect(server.packageRange, 'bytes=$offset-');
        expect(server.packageIfRange, '"${server.entry.revision}"');
        expect(await partials.list().isEmpty, isTrue);
      },
    );
  }

  test(
    'truncated transfers fail and fresh retry never appends a partial',
    () async {
      server.truncatePackage = true;
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('network'),
      );
      expect(await remote.isDownloaded(server.entry.id), isFalse);
      final staging = Directory('${temporary.path}/remote-library/downloads');
      expect(await staging.list().toList(), isEmpty);
      server.truncatePackage = false;
      expect(
        (await remote.downloadBook(config, server.entry)).id,
        server.entry.id,
      );
      expect(server.packageRequests, 2);
    },
  );

  test('one active transfer is bounded and cancellation removes only owned partials', () async {
    server.packageGate = Completer<void>();
    final first = remote.downloadBook(config, server.entry);
    final cancelled = expectLater(first, failure('cancelled'));
    await server.packageStarted.future;
    await expectLater(
      remote.downloadBook(config, server.entry),
      failure('busy'),
    );
    remote.cancelDownload();
    await cancelled;
    expect(remote.download, isNull);
    expect(await library.books(), isEmpty);
    expect(
      await Directory('${temporary.path}/remote-library/downloads')
          .list()
          .toList(),
      isEmpty,
    );
    server.packageGate!.complete();
    server.packageGate = null;
    expect(
      (await remote.downloadBook(config, server.entry)).id,
      server.entry.id,
    );
  });

  test(
    'cancelling extraction does not publish a validated but unfinished book',
    () async {
      void cancelAtImport() {
        if (remote.download?.phase == 'importing') remote.cancelDownload();
      }

      remote.addListener(cancelAtImport);
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('cancelled'),
      );
      remote.removeListener(cancelAtImport);
      expect(await library.books(), isEmpty);
      expect(await library.root.list().toList(), isEmpty);
    },
  );

  test(
    'catalog book ID and hostile ZIP paths are checked before local commit',
    () async {
      final original = server.entry;
      final other = remoteManifest(id: 'different-id');
      server.setPackage(other);
      final wrongIdentityEntry = RemoteBookEntry.fromJson({
        ...server.entry.toJson(),
        'id': original.id,
      });
      server.entry = wrongIdentityEntry;
      await expectLater(
        remote.downloadBook(config, wrongIdentityEntry),
        failure('integrity'),
      );
      expect(await library.books(), isEmpty);
      server.setPackage(remoteManifest(), extraPath: '../escape');
      await expectLater(
        remote.downloadBook(config, server.entry),
        failure('integrity'),
      );
      expect(await File('${temporary.path}/escape').exists(), isFalse);
      expect(await library.root.list().toList(), isEmpty);
    },
  );

  test('startup recovery removes owned staging only, retaining complete local copies', () async {
    final book = await remote.downloadBook(config, server.entry);
    await library.saveProgress(book, const ReadingProgress(positionMs: 64));
    await remote.close();
    final owned = Directory(
      '${temporary.path}/remote-library/downloads/download-${'a' * 43}',
    );
    await owned.create();
    await File('${owned.path}/package.part').writeAsString('partial');
    final unrelated = File(
      '${temporary.path}/remote-library/downloads/unrelated.part',
    );
    await unrelated.writeAsString('retain');
    remote = await RemoteLibrary.open(library);
    expect(await owned.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await remote.isDownloaded(book.id), isTrue);
    expect((await library.progress(book)).positionMs, 64);
  });

  test('legacy local progress migrates through remote metadata and survives replacement/removal', () async {
    final directory = await Directory('${library.root.path}/${server.entry.id}')
        .create();
    await File('${directory.path}/progress.json').writeAsString(
      jsonEncode(const ReadingProgress(positionMs: 1234, speed: 1.75).toJson()),
    );
    final streamed = ReaderBook.fromJson(
      remoteManifest(),
      '${temporary.path}/metadata-other-source',
    );
    expect((await library.progress(streamed)).positionMs, 1234);
    expect(await File('${directory.path}/progress.json').exists(), isFalse);
    await Future.wait([
      library.saveProgress(streamed, const ReadingProgress(positionMs: 2000)),
      library.saveProgress(
        streamed,
        const ReadingProgress(positionMs: 3000, speed: 2),
      ),
    ]);
    expect((await library.progress(streamed)).positionMs, 3000);
    await remote.removeDownload(streamed.id);
    expect((await library.progress(streamed)).speed, 2);
    expect(
      await File('${temporary.path}/progress/${streamed.id}.json').exists(),
      isTrue,
    );
  });
}
