import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_test_support.dart';

Uint8List archiveBytes({bool symbolicLink = false, String? extraPath}) {
  final archive = Archive()
    ..add(ArchiveFile.string('book.json', jsonEncode(remoteManifest())))
    ..add(
      ArchiveFile.bytes(
        'audio/track.wav',
        List<int>.generate(1024, (index) => index & 255),
      ),
    )
    ..add(ArchiveFile.bytes('images/cover.png', [1, 2, 3]));
  if (symbolicLink) {
    archive.add(ArchiveFile.string('link', '../outside'));
  }
  if (extraPath != null) archive.add(ArchiveFile.string(extraPath, 'unsafe'));
  final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
  if (symbolicLink) {
    // Both pinned encoders serialize mode, not ArchiveFile.symbolicLink.
    final central = signatures(bytes, 0x02014b50).last;
    final data = ByteData.sublistView(bytes);
    data.setUint16(central + 4, (3 << 8) | 20, Endian.little);
    data.setUint32(central + 38, 0xa1ff << 16, Endian.little);
  }
  return bytes;
}

List<int> signatures(Uint8List bytes, int signature) {
  final data = ByteData.sublistView(bytes);
  return [
    for (var index = 0; index + 4 <= bytes.length; index++)
      if (data.getUint32(index, Endian.little) == signature) index,
  ];
}

void main() {
  late Directory temporary;
  late BookLibrary library;
  late File package;
  var freeChecks = 0;
  setUp(() async {
    freeChecks = 0;
    temporary = await Directory.systemTemp.createTemp('remote-import-');
    library = BookLibrary(
      await Directory('${temporary.path}/books').create(),
      freeSpaceProvider: () async {
        freeChecks++;
        return 1 << 40;
      },
    );
    package = File('${temporary.path}/input.abook');
    await package.writeAsBytes(archiveBytes());
  });
  tearDown(() => temporary.delete(recursive: true));

  test(
    'incorrect CRC preserves the complete previously imported local book',
    () async {
      final existing = await library.importPackage(package.path);
      await library.saveProgress(
        existing,
        const ReadingProgress(positionMs: 1000),
      );
      final audio = await File(existing.resolve('audio/track.wav'))
          .readAsBytes();
      final bytes = archiveBytes();
      final data = ByteData.sublistView(bytes);
      final local = signatures(bytes, 0x04034b50)[1];
      final central = signatures(bytes, 0x02014b50)[1];
      final bad = data.getUint32(local + 14, Endian.little) ^ 1;
      data.setUint32(local + 14, bad, Endian.little);
      data.setUint32(central + 16, bad, Endian.little);
      await package.writeAsBytes(bytes);
      await expectLater(
        library.importPackage(package.path),
        throwsFormatException,
      );
      expect(
        await File(existing.resolve('audio/track.wav')).readAsBytes(),
        audio,
      );
      expect((await library.progress(existing)).positionMs, 1000);
      expect((await library.books()).single.directory, existing.directory);
    },
  );

  test(
    'decompressed bytes cannot exceed declared expansion even with a valid CRC',
    () async {
      final bytes = archiveBytes();
      final data = ByteData.sublistView(bytes);
      final local = signatures(bytes, 0x04034b50)[1];
      final central = signatures(bytes, 0x02014b50)[1];
      data.setUint32(local + 22, 1, Endian.little);
      data.setUint32(central + 24, 1, Endian.little);
      await package.writeAsBytes(bytes);
      await expectLater(
        library.importPackage(package.path),
        throwsFormatException,
      );
      expect(await library.root.list().toList(), isEmpty);
    },
  );

  test('central-directory limits apply before parser allocations and free-space checks', () async {
    final bytes = archiveBytes();
    final data = ByteData.sublistView(bytes);
    final eocd = signatures(bytes, 0x06054b50).last;
    data.setUint32(eocd + 12, 17 * 1024 * 1024, Endian.little);
    await package.writeAsBytes(bytes);
    await expectLater(
      library.importPackage(package.path),
      throwsFormatException,
    );
    expect(freeChecks, 0);
    expect(await library.root.list().toList(), isEmpty);
  });

  test('links, case-folded collisions and file/directory aliases are rejected before storage', () async {
    final link = archiveBytes(symbolicLink: true);
    final header = signatures(link, 0x02014b50).last;
    final attributes = ByteData.sublistView(link);
    expect(attributes.getUint16(header + 4, Endian.little) >> 8, 3);
    expect(
      (attributes.getUint32(header + 38, Endian.little) >> 16) & 0xf000,
      0xa000,
    );
    for (final bytes in [
      archiveBytes(symbolicLink: true),
      archiveBytes(extraPath: 'AUDIO/TRACK.WAV'),
      archiveBytes(extraPath: 'audio/track.wav/child'),
    ]) {
      await package.writeAsBytes(bytes);
      await expectLater(
        library.importPackage(package.path),
        throwsFormatException,
      );
      expect(freeChecks, 0);
      expect(await library.root.list().toList(), isEmpty);
    }
  });

  test('unknown ZIP compression is rejected before extraction on both archive versions', () async {
    final bytes = archiveBytes();
    final data = ByteData.sublistView(bytes);
    final local = signatures(bytes, 0x04034b50)[1];
    final central = signatures(bytes, 0x02014b50)[1];
    data.setUint16(local + 8, 93, Endian.little);
    data.setUint16(central + 10, 93, Endian.little);
    await package.writeAsBytes(bytes);
    await expectLater(
      library.importPackage(package.path),
      throwsFormatException,
    );
    expect(freeChecks, 0);
    expect(await library.root.list().toList(), isEmpty);
  });

  test(
    'missing current-space provider never falls back to invented capacity',
    () async {
      library = BookLibrary(
        library.root,
        freeSpaceProvider: () async {
          throw const FileSystemException('Volume unavailable');
        },
      );
      await expectLater(
        library.importPackage(package.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await library.root.list().toList(), isEmpty);
      expect(await package.exists(), isTrue);
    },
  );

  test(
    'cancelled import keeps package and never commits a partial destination',
    () async {
      await expectLater(
        library.importPackage(package.path, isCancelled: () => true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await package.exists(), isTrue);
      expect(await library.root.list().toList(), isEmpty);
    },
  );
}
