import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_media.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_test_support.dart';

class _ProxyOverrides extends HttpOverrides {
  final int proxyPort;
  int createdClients = 0;
  _ProxyOverrides(this.proxyPort);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    createdClients++;
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort';
    return client;
  }
}

void main() {
  late Directory temporary;
  late BookLibrary library;
  late RemoteLibrary remote;
  late RemoteFixture server;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('remote-routing-');
    library = BookLibrary(
      await Directory('${temporary.path}/books').create(),
      freeSpaceProvider: () async => 1 << 40,
    );
    remote = await RemoteLibrary.open(library);
    server = RemoteFixture();
    await server.start();
  });
  tearDown(() async {
    await remote.close();
    await server.close();
    await temporary.delete(recursive: true);
  });

  test('pairing, authenticated metadata, Range media and packages bypass an inherited HTTP proxy', () async {
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var proxyRequests = 0;
    var leakedCredentials = false;
    var leakedPairingCode = false;
    proxy.listen((request) async {
      proxyRequests++;
      leakedCredentials |=
          request.headers.value(HttpHeaders.authorizationHeader) ==
          'Bearer ${RemoteFixture.token}';
      final body = await utf8.decoder.bind(request).join();
      leakedPairingCode |= body.contains('123456');
      request.response.contentLength = 0;
      await request.response.close();
    });
    addTearDown(() => proxy.close(force: true));
    final overrides = _ProxyOverrides(proxy.port);
    await HttpOverrides.runZoned(() async {
      // Establish that this zone really routes ordinary clients through the
      // configured proxy; the production clients must override it individually.
      final baseline = HttpClient();
      try {
        final request = await baseline.getUrl(
          Uri.parse('${server.baseUrl}/v1/info'),
        );
        final response = await request.close();
        await response.drain<void>();
      } finally {
        baseline.close(force: true);
      }
      expect(proxyRequests, 1);
      expect(server.infoRequests, 0);

      final config = await remote.pair(
        name: 'Home',
        baseUrl: server.baseUrl,
        code: '123456',
        allowHttp: true,
      );
      await remote.check(config);
      final entries = await remote.refresh(config);
      final book = await remote.openBook(config, entries.single);
      // The native-side test client is deliberately direct too. This leaves
      // the bridge's independent upstream client under the hostile override.
      final native = RemoteTransport.client();
      try {
        final request = await native.getUrl(book.mediaUris['audio/track.wav']!);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=10-19');
        final response = await request.close();
        expect(response.statusCode, 206);
        final bytes = await response.fold<List<int>>(
          [],
          (all, chunk) => all..addAll(chunk),
        );
        expect(bytes, server.audio.sublist(10, 20));
      } finally {
        native.close(force: true);
        await remote.releasePlayback(book);
      }
      final downloaded = await remote.downloadBook(config, entries.single);
      expect(downloaded.isRemote, isFalse);
      expect(await remote.isDownloaded(downloaded.id), isTrue);
      expect(server.pairRequests, 1);
      expect(server.assetRequests, 1);
      expect(server.packageRequests, 1);
      expect(server.authorizedRequests, greaterThanOrEqualTo(6));
      expect(overrides.createdClients, greaterThanOrEqualTo(7));
      expect(proxyRequests, 1);
      expect(leakedCredentials, isFalse);
      expect(leakedPairingCode, isFalse);
    }, createHttpClient: overrides.createHttpClient);
  });

  test('4096-character server summaries refresh, persist and open without poisoning the catalog', () async {
    final manifest = remoteManifest()
      ..['title'] = 'T' * 4096
      ..['author'] = 'A' * 4096;
    server.setPackage(manifest);
    final config = await remote.pair(
      name: 'Home',
      baseUrl: server.baseUrl,
      code: '123456',
      allowHttp: true,
    );
    final entries = await remote.refresh(config);
    expect(entries.single.title, manifest['title']);
    expect(entries.single.author, manifest['author']);
    final book = await remote.openBook(config, entries.single);
    expect(book.title, manifest['title']);
    expect(book.author, manifest['author']);
    await remote.releasePlayback(book);
    await remote.close();
    remote = await RemoteLibrary.open(library);
    expect(remote.cachedBooks(config.id).single.title.length, 4096);
    expect(remote.cachedBooks(config.id).single.author.length, 4096);
  });

  test('summary limits still reject oversized or control-bearing server text safely', () {
    for (final field in ['title', 'author']) {
      for (final value in ['x' * 4097, 'unsafe\ntext', 'unsafe\u007ftext']) {
        expect(
          () => RemoteBookEntry.fromJson({
            ...server.entry.toJson(),
            field: value,
          }),
          throwsA(isA<RemoteLibraryException>()),
        );
      }
    }
    for (final title in ['', '   ']) {
      expect(
        () => RemoteBookEntry.fromJson({
          ...server.entry.toJson(),
          'title': title,
        }),
        throwsA(isA<RemoteLibraryException>()),
      );
    }
    expect(
      RemoteBookEntry.fromJson({...server.entry.toJson(), 'author': ''}).author,
      isEmpty,
    );
  });
}
