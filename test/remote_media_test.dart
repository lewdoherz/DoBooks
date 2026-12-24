import 'dart:async';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_test_support.dart';

Future<List<int>> responseBytes(HttpClientResponse response) =>
    response.fold<List<int>>([], (bytes, chunk) => bytes..addAll(chunk));

void main() {
  late Directory temporary;
  late RemoteLibrary remote;
  late RemoteFixture server;
  late RemoteServerConfig config;
  late ReaderBook book;
  late HttpClient nativeClient;
  late Uri audio;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('remote-media-');
    final library = BookLibrary(
      await Directory('${temporary.path}/books').create(),
      freeSpaceProvider: () async => 1 << 40,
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
    book = await remote.openBook(config, server.entry);
    audio = book.mediaUris['audio/track.wav']!;
    nativeClient = HttpClient();
  });
  tearDown(() async {
    nativeClient.close(force: true);
    await remote.close();
    await server.close();
    await temporary.delete(recursive: true);
  });

  Future<HttpClientResponse> request({
    String method = 'GET',
    String? range,
    String? ifRange,
    Uri? uri,
  }) async {
    final request = await nativeClient.openUrl(method, uri ?? audio);
    request.followRedirects = false;
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    if (ifRange != null) {
      request.headers.set(HttpHeaders.ifRangeHeader, ifRange);
    }
    return request.close();
  }

  test(
    'native media URLs bind loopback only and hide upstream credentials',
    () async {
      expect(book.isRemote, isTrue);
      expect(
        book.mediaUris.keys,
        containsAll(['audio/track.wav', 'images/cover.png']),
      );
      for (final uri in book.mediaUris.values) {
        expect(uri.host, '127.0.0.1');
        expect(uri.userInfo, isEmpty);
        expect(uri.hasQuery, isFalse);
        expect(uri.path, matches(RegExp(r'^/[A-Za-z0-9_-]{43}/\d+$')));
        expect(uri.toString(), isNot(contains(RemoteFixture.token)));
        expect(uri.toString(), isNot(contains(server.entry.id)));
      }
      final response = await request();
      expect(response.statusCode, 200);
      expect(await responseBytes(response), server.audio);
      expect(server.lastAssetAuthorization, 'Bearer ${RemoteFixture.token}');
      expect(server.packageRequests, 0);
    },
  );

  test(
    'real closed/open/suffix byte ranges preserve HTTP status and metadata',
    () async {
      final closed = await request(range: 'bytes=10-19');
      expect(closed.statusCode, 206);
      expect(closed.contentLength, 10);
      expect(
        closed.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 10-19/128',
      );
      expect(closed.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(
        closed.headers.value(HttpHeaders.etagHeader),
        '"${server.entry.revision}"',
      );
      expect(closed.headers.contentType?.mimeType, 'audio/wav');
      expect(await responseBytes(closed), server.audio.sublist(10, 20));
      final open = await request(range: 'bytes=120-');
      expect(open.statusCode, 206);
      expect(await responseBytes(open), server.audio.sublist(120));
      final suffix = await request(range: 'bytes=-5');
      expect(suffix.statusCode, 206);
      expect(await responseBytes(suffix), server.audio.sublist(123));
    },
  );

  test(
    'HEAD and If-Range are forwarded rather than emulated by downloading audio',
    () async {
      final etag = '"${server.entry.revision}"';
      final head = await request(
        method: 'HEAD',
        range: 'bytes=20-29',
        ifRange: etag,
      );
      expect(head.statusCode, 206);
      expect(head.contentLength, 10);
      expect(await responseBytes(head), isEmpty);
      expect(server.lastRange, 'bytes=20-29');
      expect(server.lastIfRange, etag);
      final mismatch = await request(
        range: 'bytes=20-29',
        ifRange: '"old-revision"',
      );
      expect(mismatch.statusCode, 200);
      expect(await responseBytes(mismatch), server.audio);
      expect(server.packageRequests, 0);
    },
  );

  test('416 is preserved and multipart ranges never reach upstream', () async {
    final outside = await request(range: 'bytes=999-');
    expect(outside.statusCode, 416);
    expect(
      outside.headers.value(HttpHeaders.contentRangeHeader),
      'bytes */128',
    );
    await outside.drain<void>();
    final before = server.assetRequests;
    final multipart = await request(range: 'bytes=0-2,10-12');
    expect(multipart.statusCode, 416);
    await multipart.drain<void>();
    expect(server.assetRequests, before);
  });

  test(
    'only mapped asset paths are exposed, including validated image mappings',
    () async {
      final before = server.assetRequests;
      for (final path in [
        '/book.json',
        '/${audio.pathSegments.first}/999',
        '/v1/books',
        '/package.abook',
      ]) {
        final denied = await request(uri: audio.replace(path: path));
        expect(denied.statusCode, 404);
        await denied.drain<void>();
      }
      final query = await request(
        uri: audio.replace(query: 'path=audio/track.wav'),
      );
      expect(query.statusCode, 404);
      await query.drain<void>();
      expect(server.assetRequests, before);
      final image = await request(uri: book.mediaUris['images/cover.png']);
      expect(image.headers.contentType?.mimeType, 'image/png');
      expect(await responseBytes(image), server.image);
    },
  );

  test(
    'an illustration failure never raises an audio interruption event',
    () async {
      final errors = <String>[];
      final subscription = book.mediaErrors!.listen(errors.add);
      server.missingImage = true;
      final missing = await request(uri: book.mediaUris['images/cover.png']);
      expect(missing.statusCode, 404);
      await missing.drain<void>();
      final narration = await request();
      expect(await responseBytes(narration), server.audio);
      expect(errors, isEmpty);
      await subscription.cancel();
    },
  );

  test(
    'upstream redirects cannot leak auth and emit a safe audio failure',
    () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      target.listen((request) async {
        requests++;
        await request.response.close();
      });
      addTearDown(() => target.close(force: true));
      final error = book.mediaErrors!.first;
      server.redirectAssets = Uri.parse(
        'http://127.0.0.1:${target.port}/steal',
      );
      final failed = await request();
      expect(failed.statusCode, 502);
      await failed.drain<void>();
      final message = await error.timeout(const Duration(seconds: 5));
      expect(message, isNot(contains(RemoteFixture.token)));
      expect(message, isNot(contains(audio.toString())));
      expect(message, isNot(contains(server.baseUrl)));
      expect(requests, 0);
    },
  );

  test(
    'truncated upstream audio fails the native body and emits an interruption',
    () async {
      server.truncateAudio = true;
      final error = book.mediaErrors!.first;
      var failed = false;
      try {
        final response = await request();
        final bytes = await responseBytes(response);
        failed =
            response.statusCode != 200 || bytes.length != server.audio.length;
      } catch (_) {
        failed = true;
      }
      expect(failed, isTrue);
      final message = await error.timeout(const Duration(seconds: 5));
      expect(message, contains('interrupted'));
      expect(message, isNot(contains(RemoteFixture.token)));
      expect(message, isNot(contains(audio.toString())));
    },
  );

  test(
    'native seek cancellation and reader release do not emit upstream failures',
    () async {
      server.audioGate = Completer<void>();
      final errors = <String>[];
      final subscription = book.mediaErrors!.listen(errors.add);
      final pending = request();
      final ignored = pending.then<void>((response) async {
        try {
          await response.drain<void>();
        } catch (_) {}
      }, onError: (Object _, StackTrace _) {});
      await server.audioStarted.future;
      nativeClient.close(force: true);
      server.audioGate!.complete();
      await ignored;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(errors, isEmpty);
      await remote.releasePlayback(book);
      expect(errors, isEmpty);
      await subscription.cancel();
      nativeClient = HttpClient();
      await expectLater(request(), throwsA(isA<SocketException>()));
    },
  );

  test('closing the player then the book cancels stalled audio', () async {
    server.audioGate = Completer<void>();
    final errors = <String>[];
    final subscription = book.mediaErrors!.listen(errors.add);
    final reading = request()
        .then<void>((response) async {
          await response.drain<void>();
        })
        .catchError((Object _) {
          // The simulated player deliberately disconnects.
        });
    await server.audioStarted.future;
    // Let the bridge consume the headers. The fixture holds back all bytes.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    nativeClient.close(force: true);
    await reading.timeout(const Duration(seconds: 5));
    await remote.releasePlayback(book);
    expect(errors, isEmpty);
    await subscription.cancel();
  });

  test('closing owned playback stops listening at its ephemeral URL', () async {
    await remote.releasePlayback(book);
    await expectLater(request(), throwsA(isA<SocketException>()));
  });
}
