import 'dart:io';

import 'package:audiosubs_reader/library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Import a prepared Hybrid package and resolve every highlight after reopening', () async {
    final input = Platform.environment['DOBOOKS_HYBRID_PACKAGE'];
    if (input == null || !await File(input).exists()) {
      fail('Set DOBOOKS_HYBRID_PACKAGE to a local Hybrid .abook file.');
    }
    final root = await Directory.systemTemp.createTemp('dobooks-hybrid-');
    addTearDown(() => root.delete(recursive: true));
    // The native storage bridge is absent in Flutter tests. The test needs
    // temporary disk space for a complete unpacked copy of the book.
    final library = BookLibrary(root, freeSpaceProvider: () async => 1 << 40);
    final imported = await library.importPackage(input);
    final book = (await BookLibrary(root).books()).single;
    expect(book.id, imported.id);
    expect(book.alignment['engine'], 'hybrid');
    expect(book.alignment['hybridAdded'], greaterThanOrEqualTo(0));
    expect(book.tracks, isNotEmpty);
    for (final track in book.tracks) {
      expect(await File(book.resolve(track.path)).length(), greaterThan(0));
    }
    expect(book.cues, isNotEmpty);
    for (final cue in book.cues) {
      if (!identical(book.cueAt(cue.track, cue.startMs), cue) ||
          !identical(book.cueAt(cue.track, cue.endMs - 1), cue)) {
        fail('Incorrect cue lookup on track ${cue.track} at ${cue.startMs} ms');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
