import 'dart:io';

import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test(
    'Shared positions require a pairing, current edition and matching version',
    () async {
      final root = await Directory.systemTemp.createTemp('dobooks-positions-');
      addTearDown(() => root.delete(recursive: true));
      final books = await Directory('${root.path}/books').create();
      await serverPackage(books);
      Future<LibraryServer> start(bool enabled) async {
        final server = await LibraryServer.start(
          LibraryServerOptions(
            libraryDirectory: books,
            configurationDirectory: Directory('${root.path}/config'),
            port: 0,
            syncProgress: enabled,
          ),
        );
        addTearDown(server.stop);
        return server;
      }

      var server = await start(true);
      final client = serverTestClient();
      addTearDown(() => client.close(force: true));
      Future<String> pair() async {
        final res = await wire(
          client,
          server.port,
          '/v1/pair',
          method: 'POST',
          body: {
            'code': server.generatePairingCode().code,
            'deviceName': 'Test',
          },
        );
        return res.json['token'] as String;
      }

      final first = await pair(), second = await pair();
      Future<Map<String, dynamic>> entry() async {
        final response = await wire(
          client,
          server.port,
          '/v1/books',
          token: first,
        );
        return response.json['books'][0] as Map<String, dynamic>;
      }

      final book = await entry();
      expect(book['syncManifest'], matches(RegExp(r'^[a-f0-9]{64}$')));
      final path = '/v1/books/lan-book/${book['revision']}/progress';
      Future<WireResponse> get() =>
          wire(client, server.port, path, token: first);
      Future<WireResponse> save(
        String token,
        int version,
        int ms, {
        int track = 0,
      }) => wire(
        client,
        server.port,
        path,
        token: token,
        method: 'POST',
        body: {
          'version': version,
          'track': track,
          'positionMs': ms,
          'speed': 2,
        },
      );
      expect((await wire(client, server.port, path)).status, 401);
      expect((await get()).json, {'version': 0});
      expect((await save(first, 0, 4001)).status, 400);
      expect((await save(first, 0, -1)).status, 400);
      expect((await save(first, 0, 4, track: 1)).status, 400);
      expect((await save(first, -1, 4)).status, 400);
      final stale = path.replaceFirst(book['revision'] as String, 'a' * 64);
      expect(
        (await wire(client, server.port, stale, token: first)).status,
        409,
      );
      final responses = await Future.wait([
        save(first, 0, 1000),
        save(second, 0, 2000),
      ]);
      expect(
        responses.map((r) => r.json['accepted']),
        unorderedEquals([true, false]),
      );
      final position = (await get()).json;
      expect(position['version'], 1);
      expect(position.containsKey('speed'), false);
      expect(
        (await save(first, 0, position['positionMs'] as int)).json['version'],
        1,
      );
      expect((await save(second, 1, 121)).json['accepted'], true);
      await server.stop();
      server = await start(true);
      expect((await get()).json, {
        'version': 2,
        'track': 0,
        'positionMs': 121,
        'savedAt': greaterThan(0),
      });
      await server.stop();
      server = await start(false);
      expect((await entry()).containsKey('syncManifest'), false);
      expect((await get()).status, 404);
      expect((await save(first, 2, 600)).status, 405);
    },
  );
}
