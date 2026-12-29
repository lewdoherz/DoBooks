import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  group('exact single byte ranges', () {
    test('closed, open, suffix, clamped end and full suffix boundaries', () {
      for (final item in <String, List<int>>{
        'bytes=0-0': [0, 0],
        'bytes=15-15': [15, 15],
        'bytes=4-': [4, 15],
        'bytes=-4': [12, 15],
        'bytes=-16': [0, 15],
        'bytes=-99': [0, 15],
        'bytes=0-99': [0, 15],
        'bytes=-999999999999999999999999': [0, 15],
        'bytes=0-999999999999999999999999': [0, 15],
        'bytes=000000000000000000000003-000000000000000000000007': [3, 7],
      }.entries) {
        final range = ByteRange.parse(item.key, 16);
        expect([range.start, range.end], item.value, reason: item.key);
        expect(range.length, item.value[1] - item.value[0] + 1);
      }
    });
    test('empty, reversed, overflow, missing, multipart and wrong-unit ranges fail', () {
      for (final value in [
        'bytes=',
        'bytes=-',
        'bytes=-0',
        'bytes=16-',
        'bytes=7-6',
        'bytes=0-1,4-5',
        'items=0-1',
        'bytes=+1-2',
        'bytes=999999999999999999999999-',
        'bytes= 0-1',
      ]) {
        expect(
          () => ByteRange.parse(value, 16),
          throwsFormatException,
          reason: value,
        );
      }
      expect(() => ByteRange.parse('bytes=0-0', 0), throwsFormatException);
    });
  });

  group('authenticated real HTTP server', () {
    late Directory temporary, source;
    late LibraryServer server;
    late HttpClient client;
    late String token, revision;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('server-http-test-');
      addTearDown(() => temporary.delete(recursive: true));
      source = await Directory('${temporary.path}/books').create();
      await serverPackage(
        source,
        extraPath: 'private-note.txt',
        storedAudio: true,
      );
      server = await LibraryServer.start(
        LibraryServerOptions(
          libraryDirectory: source,
          configurationDirectory: Directory('${temporary.path}/config'),
          port: 0,
        ),
      );
      addTearDown(server.stop);
      client = serverTestClient();
      addTearDown(() => client.close(force: true));
      final pair = await wire(
        client,
        server.port,
        '/v1/pair',
        method: 'POST',
        body: {
          'code': server.generatePairingCode().code,
          'deviceName': 'Test reader',
        },
      );
      expect(pair.status, 200);
      token = pair.json['token'] as String;
      final catalog = await wire(
        client,
        server.port,
        '/v1/books',
        token: token,
      );
      revision = catalog.json['books'][0]['revision'] as String;
    });
    String bookPath(String tail) => '/v1/books/lan-book/$revision/$tail';

    test('completed chunked pairing preserves keep-alive for subsequent authorized requests', () async {
      for (var i = 0; i < 3; i++) {
        final paired = await wire(
          client,
          server.port,
          '/v1/pair',
          method: 'POST',
          body: {
            'code': server.generatePairingCode().code,
            'deviceName': 'Keep-alive device $i',
          },
        );
        expect(paired.status, 200);
        final catalog = await wire(
          client,
          server.port,
          '/v1/books',
          token: paired.json['token'] as String,
        );
        expect(catalog.status, 200);
        expect(catalog.json['books'], hasLength(1));
      }
    });

    test('public discovery is minimal; protected routes require auth and revocation is real', () async {
      final info = await wire(client, server.port, '/v1/info');
      expect(info.status, 200);
      expect(info.json, {
        'protocol': 1,
        'serverId': server.serverId,
        'name': 'DoBooks library',
      });
      for (final path in [
        '/v1/books',
        bookPath('manifest'),
        bookPath('package'),
        bookPath('assets/audio/one.mp3'),
      ]) {
        expect((await wire(client, server.port, path)).status, 401);
        expect(
          (await wire(client, server.port, path, token: 'wrong')).status,
          401,
        );
      }
      final manifest = await wire(
        client,
        server.port,
        bookPath('manifest'),
        token: token,
      );
      expect(manifest.status, 200);
      expect(manifest.json['id'], 'lan-book');
      expect(manifest.json['extraPreservedField'], 'original manifest');
      expect(
        (await wire(
          client,
          server.port,
          bookPath('assets/private-note.txt'),
          token: token,
        )).status,
        404,
      );
      await server.revokeAllClients();
      expect(
        (await wire(client, server.port, '/v1/books', token: token)).status,
        401,
      );
    });

    test('media GET and HEAD have exact lengths, MIME, ETag and single-range metadata', () async {
      final path = bookPath('assets/audio/one.mp3');
      final full = await wire(client, server.port, path, token: token);
      expect(full.status, 200);
      expect(full.bytes, List.generate(16, (i) => i));
      expect(full.header('content-length'), '16');
      expect(full.header('content-type'), 'audio/mpeg');
      expect(full.header('accept-ranges'), 'bytes');
      expect(full.header('etag'), '"$revision"');
      for (final method in ['GET', 'HEAD']) {
        final partial = await wire(
          client,
          server.port,
          path,
          token: token,
          method: method,
          headers: {'Range': 'bytes=3-7', 'If-Range': '"$revision"'},
        );
        expect(partial.status, 206);
        expect(partial.header('content-length'), '5');
        expect(partial.header('content-range'), 'bytes 3-7/16');
        expect(partial.bytes, method == 'HEAD' ? [] : [3, 4, 5, 6, 7]);
        final suffix = await wire(
          client,
          server.port,
          path,
          token: token,
          method: method,
          headers: {'Range': 'bytes=-2'},
        );
        expect(suffix.status, 206);
        expect(suffix.header('content-range'), 'bytes 14-15/16');
        expect(suffix.bytes, method == 'HEAD' ? [] : [14, 15]);
        final empty = await wire(
          client,
          server.port,
          path,
          token: token,
          method: method,
          headers: {'Range': 'bytes=16-'},
        );
        expect(empty.status, 416);
        expect(empty.header('content-range'), 'bytes */16');
        expect(empty.header('content-length'), '0');
        expect(empty.bytes, isEmpty);
      }
    });

    test('If-Range mismatch/weak/date never returns mismatched partial; multipart rejected', () async {
      final path = bookPath('assets/audio/one.mp3');
      for (final validator in [
        '"different"',
        'W/"$revision"',
        'Wed, 21 Oct 2015 07:28:00 GMT',
      ]) {
        final response = await wire(
          client,
          server.port,
          path,
          token: token,
          headers: {'Range': 'bytes=1-2', 'If-Range': validator},
        );
        expect(response.status, 200);
        expect(response.bytes, hasLength(16));
        expect(response.header('content-range'), isNull);
      }
      final response = await wire(
        client,
        server.port,
        path,
        token: token,
        headers: {'Range': 'bytes=0-1,4-5'},
      );
      expect(response.status, 416);
      expect(response.header('content-range'), 'bytes */16');
    });

    test('package route returns original bytes and supports bounded ranges and HEAD', () async {
      final bytes = await File('${source.path}/one.abook').readAsBytes();
      final path = bookPath('package');
      final full = await wire(client, server.port, path, token: token);
      expect(full.status, 200);
      expect(full.bytes, bytes);
      final end = await wire(
        client,
        server.port,
        path,
        token: token,
        headers: {'Range': 'bytes=-10'},
      );
      expect(end.status, 206);
      expect(end.bytes, bytes.sublist(bytes.length - 10));
      final head = await wire(
        client,
        server.port,
        path,
        token: token,
        method: 'HEAD',
      );
      expect(head.status, 200);
      expect(head.bytes, isEmpty);
      expect(head.header('content-length'), '${bytes.length}');
    });

    test('changed and removed sources reject old revision; refreshed ID remains stable', () async {
      await serverPackage(source, title: 'A revised title with another length');
      expect(
        (await wire(
          client,
          server.port,
          bookPath('package'),
          token: token,
        )).status,
        409,
      );
      final catalog = await wire(
        client,
        server.port,
        '/v1/books',
        token: token,
      );
      expect(catalog.json['books'][0]['id'], 'lan-book');
      final newRevision = catalog.json['books'][0]['revision'] as String;
      expect(newRevision, isNot(revision));
      revision = newRevision;
      await File('${source.path}/one.abook').delete();
      expect(
        (await wire(
          client,
          server.port,
          bookPath('manifest'),
          token: token,
        )).status,
        409,
      );
    });

    test('a truncated cached asset cannot be reported as a successful short audio file', () async {
      final cached = await server.privateDirectory
          .list(recursive: true, followLinks: false)
          .where(
            (entity) =>
                entity is File &&
                entity.uri.pathSegments.last == 'package.abook',
          )
          .toList();
      expect(cached, hasLength(1));
      await File(cached.single.path).writeAsBytes([0], flush: true);
      final response = await wire(
        client,
        server.port,
        bookPath('assets/audio/one.mp3'),
        token: token,
      );
      expect(response.status, 500);
      expect(response.bytes, isNot([0]));
    });

    test('missing revision, unsafe paths, wrong method and oversized pairing fail safely', () async {
      expect(
        (await wire(
          client,
          server.port,
          '/v1/books/lan-book/package',
          token: token,
        )).status,
        409,
      );
      expect(
        (await wire(
          client,
          server.port,
          '/v1/books/bad%2Fid/$revision/package',
          token: token,
        )).status,
        400,
      );
      expect(
        (await wire(
          client,
          server.port,
          bookPath('assets/%2e%2e/private-note.txt'),
          token: token,
        )).status,
        isIn([400, 404]),
      ); // Uri normalization must never turn traversal into access.
      final method = await wire(
        client,
        server.port,
        bookPath('package'),
        token: token,
        method: 'POST',
      );
      expect(method.status, 405);
      expect(method.header('allow'), 'GET, HEAD');
      expect(
        (await wire(
          client,
          server.port,
          '/v1/pair',
          method: 'POST',
          body: {'code': '000000', 'deviceName': List.filled(5000, 'x').join()},
        )).status,
        413,
      );
      final safe = await wire(
        client,
        server.port,
        '/v1/books/not-found/$revision/package',
        token: token,
      );
      expect(safe.status, 404);
      expect(utf8.decode(safe.bytes), isNot(contains(temporary.path)));
    });
  });

  test('non-loopback HTTP requires explicit consent before binding', () async {
    final temporary = await Directory.systemTemp.createTemp(
      'server-bind-test-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    await expectLater(
      LibraryServer.start(
        LibraryServerOptions(
          libraryDirectory: temporary,
          configurationDirectory: Directory('${temporary.path}-config'),
          bindAddress: '0.0.0.0',
          port: 0,
        ),
      ),
      throwsFormatException,
    );
  });
}
