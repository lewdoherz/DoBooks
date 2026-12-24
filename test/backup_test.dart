import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/backup.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_test_support.dart';

void main() {
  test('one-line invites use HTTPS and keep the code out of the address', () {
    final invite = LibraryInvite.parse('  books.example.com:8443  001502 ');
    expect(invite.origin.toString(), 'https://books.example.com:8443');
    expect(invite.code, '001502');
    expect(
      LibraryInvite.parse('https://books.example.com/ 123456').origin.host,
      'books.example.com',
    );
    for (final bad in [
      'http://books.example.com 123456',
      'https://user:pass@example.org 123456',
      'books.example.com/path 123456',
      'host?code=123456',
      'books.example.com 12345',
      'host#secret 123456',
      'books.example.com 123456 extra',
    ]) {
      expect(
        () => LibraryInvite.parse(bad),
        throwsA(isA<RemoteLibraryException>()),
      );
    }
  });

  test(
    'backup restores appearance, local and stream progress without credentials',
    () async {
      final tmp = await Directory.systemTemp.createTemp('reading-backup-');
      addTearDown(() => tmp.delete(recursive: true));
      Future<BookLibrary> library(String folder) async => BookLibrary(
        await Directory('${tmp.path}/$folder/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 40,
      );
      final before = await library('before');
      final fixture = RemoteFixture()..setPackage(remoteManifest());
      final file = await File('${tmp.path}/test.abook')
          .writeAsBytes(fixture.packageBytes);
      final original = await before.importPackage(file.path);
      await before.saveProgress(
        original,
        const ReadingProgress(positionMs: 1200, speed: 1.5),
      );
      await before.savePosition(
        'streamed',
        const ReadingProgress(track: 1, positionMs: 4000),
      );
      await File('${original.directory}/private.txt').writeAsString('private');
      final backup = await ReadingBackup.capture(before, [
        original,
      ], const ReaderPreferences(fontSize: 22));
      final exported = await backup.exportFolder(tmp, [original]);
      final restored = await library('after');
      final copy = await restored.importPackage(
        '${exported.path}/${original.id}.abook',
      );
      expect(copy.id, original.id);
      expect(await File('${copy.directory}/private.txt').exists(), isFalse);
      expect(
        await File(copy.resolve('audio/track.wav')).readAsBytes(),
        fixture.audio,
      );
      expect(
        await File(copy.resolve('images/cover.png')).readAsBytes(),
        fixture.image,
      );
      final appearance = await AppearanceController.load(
        File('${tmp.path}/appearance.json'),
      );
      final data = await ReadingBackup.read(
        File('${exported.path}/${ReadingBackup.filename}').openRead(),
      );
      await data.restore(restored, [copy], appearance);
      expect((await restored.progress(copy)).positionMs, 1200);
      expect((await restored.savedPositions())['streamed']?.track, 1);
      expect(appearance.value.fontSize, 22);
      expect(
        jsonDecode(utf8.decode(backup.encode())).keys,
        unorderedEquals(['format', 'appearance', 'positions']),
      );
    },
  );

  test('invalid backup IDs and oversized files fail before restore', () async {
    final bad = ReadingBackup(const ReaderPreferences(), {
      '../other': const ReadingProgress(),
    });
    await expectLater(
      ReadingBackup.read(Stream.value(bad.encode())),
      throwsFormatException,
    );
    await expectLater(
      ReadingBackup.read(
        Stream.value(List<int>.filled(ReadingBackup.maxBytes + 1, 0)),
      ),
      throwsFormatException,
    );
  });
}
