import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/server/library_index.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  late Directory temporary, source, cache;
  late LibraryIndex index;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('server-index-test-');
    source = await Directory('${temporary.path}/books').create();
    cache = await Directory('${temporary.path}/cache').create();
    index = LibraryIndex(source, cache);
  });
  tearDown(() async {
    await index.close();
    await temporary.delete(recursive: true);
  });

  test(
    'stable ID and whole-package revision; unchanged refresh reuses snapshot',
    () async {
      final file = await serverPackage(source, extraPath: 'private-note.txt');
      final originalStat = await file.stat();
      await index.refresh();
      expect(index.warnings, isEmpty);
      final first = index.books.single;
      expect(first.id, 'lan-book');
      expect(
        first.revision,
        (await sha256.bind(file.openRead()).first).toString(),
      );
      expect(first.toJson()['sha256'], first.revision);
      expect(first.packageBytes, await file.length());
      expect(
        first.expandedBytes,
        utf8.encode(jsonEncode(serverManifest())).length +
            16 +
            4 +
            utf8.encode('not a public asset').length,
      );
      expect(first.assets.keys.toSet(), {'audio/one.mp3', 'images/cover.png'});
      expect(first.assets.containsKey('private-note.txt'), isFalse);
      expect(first.assets['audio/one.mp3'], 16);
      expect(first.coverPath, 'images/cover.png');
      await index.refresh();
      expect(identical(index.books.single, first), isTrue);
      expect((await file.stat()).modified, originalStat.modified);
      expect(await index.isCurrent(first), isTrue);
      await serverPackage(source, title: 'Changed title of a different length');
      expect(await index.isCurrent(first), isFalse);
      await index.refresh();
      expect(index.books.single.id, first.id);
      expect(index.books.single.revision, isNot(first.revision));
      await file.delete();
      await index.refresh();
      expect(index.books, isEmpty);
      expect(index.knownId('lan-book'), isTrue);
    },
  );

  test('conflicting IDs reject every conflicting copy; identical copies are stable', () async {
    final first = await serverPackage(source);
    await first.copy('${source.path}/same.abook');
    await index.refresh();
    expect(index.books, hasLength(1));
    expect(index.warnings, isEmpty);
    await serverPackage(
      source,
      filename: 'conflict.abook',
      title: 'Conflicting book',
    );
    await index.refresh();
    expect(index.books, isEmpty);
    expect(index.warnings.single, contains('Conflicting packages'));
    await File('${source.path}/conflict.abook').delete();
    await index.refresh();
    expect(index.books.single.id, 'lan-book');
  });

  test('bad ZIP, traversal, duplicate paths, missing assets and device state are not published', () async {
    await File('${source.path}/broken.abook').writeAsString('not a zip');
    await serverPackage(
      source,
      filename: 'traversal.abook',
      extraPath: '../escape.txt',
    );
    await serverPackage(
      source,
      filename: 'duplicate.abook',
      extraPath: 'AUDIO/ONE.MP3',
    );
    await serverPackage(source, filename: 'missing.abook', audio: false);
    await serverPackage(
      source,
      filename: 'state.abook',
      extraPath: 'progress.json',
    );
    await index.refresh();
    expect(index.books, isEmpty);
    expect(index.warnings, hasLength(5));
    expect(index.warnings.join(), isNot(contains(source.path)));
    expect(await File('${temporary.path}/escape.txt').exists(), isFalse);
  });

  test(
    'invalid wire summaries are warned instead of poisoning the catalog',
    () async {
      await serverPackage(source, filename: 'empty-title.abook', title: '');
      await serverPackage(
        source,
        filename: 'control-title.abook',
        title: 'Unsafe\nTitle',
      );
      await serverPackage(
        source,
        filename: 'control-author.abook',
        author: 'Unsafe\u007fAuthor',
      );
      await serverPackage(
        source,
        filename: 'good.abook',
        id: 'good-book',
        author: '',
      );
      await index.refresh();
      expect(index.books.single.id, 'good-book');
      expect(index.books.single.author, '');
      expect(index.warnings, hasLength(3));
    },
  );

  test(
    'package, expanded output, entry count and shared cache are bounded',
    () async {
      await serverPackage(source);
      for (final limits in [
        const ServerIndexLimits(packageBytes: 1),
        const ServerIndexLimits(expandedBytes: 1),
        const ServerIndexLimits(entries: 1),
        const ServerIndexLimits(cacheBytes: 1),
        const ServerIndexLimits(metadataBytes: 1),
      ]) {
        await index.close();
        await cache.create();
        index = LibraryIndex(source, cache, limits: limits);
        await index.refresh();
        expect(index.books, isEmpty);
        expect(index.warnings, hasLength(1));
      }
    },
  );

  test(
    'CRC damage is rejected rather than publishing corrupt extracted audio',
    () async {
      final file = await serverPackage(source);
      final bytes = await file.readAsBytes();
      var changed = false;
      for (var i = 0; i + 20 < bytes.length; i++) {
        if (bytes[i] == 0x50 &&
            bytes[i + 1] == 0x4b &&
            bytes[i + 2] == 0x01 &&
            bytes[i + 3] == 0x02) {
          bytes[i + 16] ^=
              1; // Central-directory CRC, not an arbitrary ZIP failure.
          changed = true;
          break;
        }
      }
      expect(changed, isTrue);
      await file.writeAsBytes(bytes, flush: true);
      await index.refresh();
      expect(index.books, isEmpty);
      expect(index.warnings, hasLength(1));
    },
  );

  test(
    'package-count overflow publishes no arbitrary partial library',
    () async {
      await index.close();
      await cache.create();
      index = LibraryIndex(
        source,
        cache,
        limits: const ServerIndexLimits(packages: 1),
      );
      await serverPackage(source);
      await index.refresh();
      expect(index.books, hasLength(1));
      await serverPackage(source, filename: 'two.abook', id: 'other-book');
      await index.refresh();
      expect(index.books, isEmpty);
      expect(index.warnings.single, contains('no books are published'));
    },
  );

  test(
    'symlink packages never expose files outside the library',
    () async {
      final outside = await serverPackage(temporary);
      final link = Link('${source.path}/outside.abook');
      // Windows CI must not require Developer Mode or elevation just for links.
      await link.create(outside.path);
      await index.refresh();
      expect(index.books, isEmpty);
    },
    skip: Platform.isWindows
        ? 'Windows symlink privilege is not assumed.'
        : false,
  );
}
