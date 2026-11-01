import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_cover.dart';
import 'package:audiosubs_reader/remote_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late BookLibrary library;
  late RemoteCoverCache covers;
  late HttpServer server;
  late RemoteServerConfig config;
  final image = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42AAAAAASUVORK5CYII=',
  );
  final revision = List.filled(64, 'a').join();
  var available = 1 << 40;
  var oversized = false;
  var wrongRevision = false;
  var requests = 0;
  RemoteBookEntry entry([String? version]) => RemoteBookEntry(
    id: 'cover-book',
    title: 'The River Bank',
    author: 'Kenneth Grahame',
    revision: version ?? revision,
    sha256: version ?? revision,
    packageBytes: 1000,
    expandedBytes: 2000,
    coverPath: 'images/cover.png',
  );

  setUp(() async {
    available = 1 << 40;
    oversized = false;
    wrongRevision = false;
    requests = 0;
    directory = await Directory.systemTemp.createTemp('remote-cover-');
    library = BookLibrary(
      await Directory('${directory.path}/books').create(),
      freeSpaceProvider: () async => available,
    );
    covers = RemoteCoverCache(library);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    config = RemoteServerConfig(
      id: 'cover-source',
      name: 'Public domain',
      baseUrl: 'http://127.0.0.1:${server.port}',
      token: 'cover-test-token',
      serverId: 'cover-server',
      allowHttp: true,
    );
    server.listen((request) async {
      requests++;
      try {
        if (request.headers.value(HttpHeaders.authorizationHeader) !=
            'Bearer cover-test-token') {
          request.response.statusCode = HttpStatus.unauthorized;
        } else {
          request.response.contentLength = oversized
              ? RemoteCoverCache.maximumBytes + 1
              : image.length;
          request.response.headers.set(
            HttpHeaders.etagHeader,
            '"${wrongRevision ? List.filled(64, 'b').join() : revision}"',
          );
          if (!oversized) request.response.add(image);
        }
        await request.response.close();
      } catch (_) {
        // The client intentionally closes an over-budget or mismatched body.
      }
    });
  });
  tearDown(() async {
    await covers.close();
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  test('authenticated artwork remains available offline without claiming a local audiobook', () async {
    final cached = await covers.load(config, entry());
    expect(await cached!.readAsBytes(), image);
    expect(await library.books(), isEmpty);
    await server.close(force: true);
    final offline = await covers.load(config, entry());
    expect(await offline!.readAsBytes(), image);
    expect(requests, 1);
  });

  test(
    'revision mismatch cannot replace a complete cached illustration',
    () async {
      final cached = await covers.load(config, entry());
      final next = List.filled(64, 'c').join();
      wrongRevision = true;
      expect(await covers.load(config, entry(next)), isNull);
      expect(await cached!.readAsBytes(), image);
      final files = await Directory('${directory.path}/remote-library/covers')
          .list()
          .toList();
      expect(files.where((file) => file.path.endsWith('.part')), isEmpty);
    },
  );

  test(
    'artwork budget and unavailable storage never start an audiobook download',
    () async {
      available = 0;
      expect(await covers.load(config, entry()), isNull);
      expect(requests, 0);
      available = 1 << 40;
      oversized = true;
      expect(await covers.load(config, entry()), isNull);
      expect(await library.books(), isEmpty);
      final files = await Directory('${directory.path}/remote-library/covers')
          .list()
          .toList();
      expect(files, isEmpty);
    },
  );
}
