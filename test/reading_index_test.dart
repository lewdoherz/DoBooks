import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_search.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/reading_index.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test(
    'Index round-trips offsets, overlapping times and track resets',
    () async {
      final raw =
          jsonDecode(jsonEncode(serverManifest())) as Map<String, dynamic>;
      raw['tracks'].add({
        'path': 'audio/next.mp3',
        'title': 'Next',
        'durationMs': 50000,
      });
      raw['blocks'][0]['runs'][0]['text'] = 'Hello world. × 🌏';
      raw['blocks'][0]['runs'][0]['bold'] = true;
      raw['cues'].addAll([
        for (int n = 0; n < 400; n++)
          {
            'track': 1,
            'startMs': n * 90,
            'endMs': n * 90 + 100 + n % 20,
            'blockId': 'p1',
            'start': n % 7,
            'end': n % 7 + 5,
          },
      ]);
      final b = ReaderBook.fromJson(raw, 'reader');
      final bytes = ReadingIndex.encode(b)!;
      expect(bytes.length, lessThan(jsonEncode(raw).length ~/ 6));
      final copy = await ReadingIndex.decode(bytes, 'reader');
      expect(copy.blocks.first.text, b.blocks.first.text);
      expect(copy.blocks.first.runs.first.bold, isTrue);
      expect(copy.tracks.last.title, 'Next');
      for (final (i, c) in copy.cues.indexed) {
        final o = b.cues[i];
        expect(
          (c.track, c.startMs, c.endMs, c.blockId, c.start, c.end),
          (o.track, o.startMs, o.endMs, o.blockId, o.start, o.end),
        );
      }
      expect(copy.cues.length, b.cues.length);
      expect(
        BookSearch(copy).find('🌏').single.end,
        copy.blocks.first.text.length,
      );
      for (final bad in [
        [128],
        [0, 0, 0, 0, 0, 0],
        [0, 0, 2, 40, 0, 2],
      ]) {
        await expectLater(
          ReadingIndex.decode(
            Uint8List.fromList(
              gzip.encode(
                utf8.encode(jsonEncode({...raw, 'delta1': base64Encode(bad)})),
              ),
            ),
            'reader',
          ),
          throwsFormatException,
        );
      }
    },
  );
  test('Only paired readers can fetch indexes. Pinned illustrated text survives eviction and restart without audio', () async {
    final tmp = await Directory.systemTemp.createTemp('ebooks-');
    addTearDown(() => tmp.delete(recursive: true));
    final source = await Directory('${tmp.path}/source').create();
    await serverPackage(source);
    final server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: source,
        configurationDirectory: Directory('${tmp.path}/cfg'),
        syncProgress: true,
        port: 0,
      ),
    );
    addTearDown(server.stop);
    final lib = BookLibrary(await Directory('${tmp.path}/books').create());
    final client = await RemoteLibrary.open(lib);
    addTearDown(client.close);
    final s = await client.pair(
      name: 'tablet',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    final e = (await client.refresh(s)).single;
    expect(e.indexBytes, greaterThan(0));
    final http = serverTestClient();
    addTearDown(() => http.close(force: true));
    final path = '/v1/books/${e.id}/${e.revision}/reading-index';
    expect((await wire(http, server.port, path)).status, 401);
    expect(
      (await wire(
        http,
        server.port,
        path.replaceFirst(e.revision, 'a' * 64),
        token: s.token,
      )).status,
      409,
    );
    final bad = RemoteBookEntry.fromJson({
      ...e.toJson(),
      'indexHash': '0' * 64,
    });
    await expectLater(
      client.indexBook(s, bad),
      throwsA(isA<RemoteLibraryException>()),
    );
    await client.prepareReading();
    expect(await client.cacheSize(), e.indexBytes);
    expect(client.hasEbook(s, e), isFalse);
    final legacy = RemoteBookEntry.fromJson(
      {...e.toJson()}..remove('indexVersion'),
    );
    expect((await client.indexBook(s, legacy)).cues.single.end, 5);
    await client.setKeepEbooks(true);
    await client.prepareReading();
    expect(client.hasEbook(s, e), isTrue);
    expect(await client.isDownloaded(e.id), isFalse);
    await client.cacheSize(clear: true);
    expect(await client.cacheSize(), 0);
    await client.close();
    await server.stop();
    final reader = await RemoteLibrary.open(lib);
    addTearDown(reader.close);
    expect(reader.keepEbooks, isTrue);
    expect(reader.ebookBytes, greaterThan(0));
    expect(reader.hasEbook(s, e), isTrue);
    final book = await reader.openBook(s, e);
    expect(book.blocks.first.text, 'Hello world.');
    expect(book.mediaUris.keys, ['audio/one.mp3']);
    expect(await File(book.resolve(book.blocks.last.image!)).readAsBytes(), [
      137,
      80,
      78,
      71,
    ]);
    expect(await File(book.resolve(book.tracks.first.path)).exists(), isFalse);
    await reader.releasePlayback(book);
    await reader.setKeepEbooks(false);
    await reader.removeEbook(s, e);
    expect(reader.ebookBytes, 0);
  });
}
