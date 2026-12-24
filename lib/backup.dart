import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'appearance.dart';
import 'book.dart';
import 'library.dart';

/// Deliberately excludes credentials, server details, model weights and terms.
class ReadingBackup {
  static const maxBytes = 8 * 1024 * 1024;
  static const filename = 'DoBooks-reading.json';
  final ReaderPreferences preferences;
  final Map<String, ReadingProgress> positions;
  const ReadingBackup(this.preferences, this.positions);

  static Future<ReadingBackup> capture(
    BookLibrary library,
    List<ReaderBook> books,
    ReaderPreferences preferences,
  ) async {
    // Opening progress also migrates older positions stored inside book folders.
    for (final book in books) {
      await library.progress(book);
    }
    return ReadingBackup(preferences, await library.savedPositions());
  }

  Uint8List encode() {
    final bytes = utf8.encode(
      jsonEncode({
        'format': 'dobooks-reading-1',
        'appearance': preferences.toJson(),
        'positions': positions.map((k, v) => MapEntry(k, v.toJson())),
      }),
    );
    if (bytes.length > maxBytes) {
      throw const FormatException('Backup exceeds 8 MiB.');
    }
    return bytes;
  }

  static Future<ReadingBackup> read(Stream<List<int>> stream) async {
    final bytes = BytesBuilder();
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const FormatException('Backup exceeds 8 MiB.');
      }
      bytes.add(chunk);
    }
    const invalid = FormatException('Choose a DoBooks reading backup.');
    final data = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (data is! Map<String, dynamic> ||
        data['format'] != 'dobooks-reading-1') {
      throw invalid;
    }
    final appearance = data['appearance'];
    final raw = data['positions'];
    if (appearance is! Map<String, dynamic> ||
        appearance['schemaVersion'] != 1 ||
        raw is! Map<String, dynamic>) {
      throw invalid;
    }
    final positions = <String, ReadingProgress>{};
    for (final entry in raw.entries) {
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(entry.key) ||
          entry.value is! Map<String, dynamic>) {
        throw invalid;
      }
      safeBookPath(entry.key);
      final position = ReadingProgress.fromJson(entry.value);
      if (position.track >= 100000 || position.positionMs > 0x7fffffffffff) {
        throw invalid;
      }
      positions[entry.key] = position;
    }
    return ReadingBackup(ReaderPreferences.fromJson(appearance), positions);
  }

  Future<void> restore(
    BookLibrary library,
    List<ReaderBook> books,
    AppearanceController appearance,
  ) async {
    for (final book in books) {
      final value = positions[book.id];
      if (value != null &&
          (value.track >= book.tracks.length ||
              value.positionMs > book.tracks[value.track].durationMs + 2000)) {
        throw const FormatException(
          'A saved position does not match this edition.',
        );
      }
    }
    for (final entry in positions.entries) {
      await library.savePosition(entry.key, entry.value);
    }
    await appearance.update(preferences);
    await appearance.flush();
  }

  Future<Directory> exportFolder(
    Directory target,
    List<ReaderBook> books,
  ) async {
    final dest = await target.createTemp('DoBooks-');
    for (final book in books) {
      final directory = book.directory;
      final output = p.join(dest.path, '${book.id}.abook');
      await Isolate.run(() => _exportBook(directory, output));
    }
    await File(p.join(dest.path, filename)).writeAsBytes(encode(), flush: true);
    return dest;
  }

  static Future<void> _exportBook(String directory, String output) async {
    final book = await ReaderBook.load(directory);
    final paths = {
      'book.json',
      ...book.tracks.map((t) => t.path),
      ...book.blocks.map((b) => b.image).whereType<String>(),
    };
    final root = await Directory(directory).resolveSymbolicLinks();
    final temporary = File('$output.partial');
    final encoder = ZipFileEncoder()
      ..create(temporary.path, level: ZipFileEncoder.store);
    try {
      for (final name in paths) {
        final file = File(book.resolve(name));
        if (!p.isWithin(root, await file.resolveSymbolicLinks())) {
          throw const FormatException('Book file is outside its directory.');
        }
        await encoder.addFile(file, name, ZipFileEncoder.store);
      }
    } finally {
      await encoder.close();
    }
    await temporary.rename(output);
  }
}
