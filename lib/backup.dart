import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'appearance.dart';
import 'annotations.dart';
import 'passage_store.dart';
import 'book.dart';
import 'book_details.dart';
import 'details_store.dart';
import 'library.dart';
import 'listening.dart';
import 'reading_plan.dart';
import 'plan_store.dart';

/// Deliberately excludes credentials, server details, model weights and terms.
class ReadingBackup {
  static const maxBytes = 32 * 1024 * 1024;
  static const filename = 'DoBooks-reading.json';
  final ReaderPreferences preferences;
  final Map<String, ReadingProgress> positions;
  final Map<String, Annotations> passages;
  final Map<String, BookDetails> details;
  final Map<String, ReadingPlan> plans;
  final ActivityArchive? history;
  static final _key = RegExp(r'^[a-f0-9]{64}$');
  const ReadingBackup(
    this.preferences,
    this.positions, [
    this.passages = const {},
    this.details = const {},
    this.plans = const {},
    this.history,
  ]);

  static Future<ReadingBackup> capture(
    BookLibrary library,
    List<ReaderBook> books,
    ReaderPreferences preferences, {
    ListeningLog? log,
  }) async {
    // Opening progress also migrates older positions stored inside book folders.
    for (final book in books) {
      await library.progress(book);
    }
    final passages = <String, Annotations>{};
    final folder = PassageStore.directory(library);
    if (await folder.exists()) {
      var bytes = 0;
      await for (final item in folder.list(followLinks: false)) {
        if (item is! File ||
            !_key.hasMatch(p.basenameWithoutExtension(item.path)) ||
            p.extension(item.path) != '.json') {
          continue;
        }
        bytes += await item.length();
        if (bytes > maxBytes) {
          throw const FormatException('Backup exceeds 32 MiB.');
        }
        passages[p.basenameWithoutExtension(item.path)] =
            await PassageStore.read(item);
      }
    }
    return ReadingBackup(
      preferences,
      await library.savedPositions(),
      passages,
      await DetailsStore(library).capture(maxBytes),
      await PlanStore(library).capture(maxBytes),
      await (log ?? ListeningLog(library.root)).archive(),
    );
  }

  Uint8List encode() {
    final bytes = utf8.encode(
      jsonEncode({
        'format': 'dobooks-reading-1',
        'appearance': preferences.toJson()
          ..remove('displayTiming')
          ..remove('styleLink'),
        if (history != null) 'activity': history,
        if (details.isNotEmpty) 'details': details,
        if (plans.isNotEmpty) 'plans': plans,
        if (passages.isNotEmpty) 'passages': passages,
        'positions': positions.map((k, v) => MapEntry(k, v.toJson())),
      }),
    );
    if (bytes.length > maxBytes) {
      throw const FormatException('Backup exceeds 32 MiB.');
    }
    return bytes;
  }

  static Future<ReadingBackup> read(Stream<List<int>> stream) async {
    final bytes = BytesBuilder();
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const FormatException('Backup exceeds 32 MiB.');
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
    final rawPlans = data['plans'] ?? <String, dynamic>{};
    if (rawPlans is! Map<String, dynamic> ||
        rawPlans.keys.any((k) => !_key.hasMatch(k))) {
      throw invalid;
    }
    final edits = data['details'] ?? <String, dynamic>{};
    if (edits is! Map<String, dynamic> ||
        edits.keys.any((k) => !_key.hasMatch(k))) {
      throw invalid;
    }
    final rawMarks = data['passages'] ?? <String, dynamic>{};
    if (rawMarks is! Map<String, dynamic> ||
        rawMarks.keys.any((k) => !_key.hasMatch(k))) {
      throw invalid;
    }
    final saved = rawMarks.map((k, v) => MapEntry(k, Annotations.parse(v)));
    return ReadingBackup(
      ReaderPreferences.fromJson(appearance),
      positions,
      saved,
      edits.map((k, v) => MapEntry(k, BookDetails.parse(v))),
      rawPlans.map((k, v) => MapEntry(k, ReadingPlan.parse(v))),
      data['activity'] == null ? null : ActivityArchive.parse(data['activity']),
    );
  }

  Future<void> restore(
    BookLibrary library,
    List<ReaderBook> books,
    AppearanceController appearance, {
    ListeningLog? log,
  }) async {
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
    final merged = <File, Annotations>{};
    for (final entry in passages.entries) {
      if (!_key.hasMatch(entry.key)) {
        throw const FormatException('Invalid passage reference.');
      }
      final file = File(
        p.join(PassageStore.directory(library).path, '${entry.key}.json'),
      );
      merged[file] = await file.exists()
          ? (await PassageStore.read(file)).merge(entry.value)
          : entry.value;
    }
    final store = DetailsStore(library);
    final updates = <String, ShelfRecord>{};
    for (final entry in details.entries) {
      final current = await store.read(entry.key);
      if (!current.value.same(entry.value)) {
        updates[entry.key] = current.edit(entry.value);
      }
    }
    final planStore = PlanStore(library);
    final planUpdates = <String, PlanRecord>{};
    for (final entry in plans.entries) {
      final current = await planStore.read(entry.key);
      if (!current.value.same(entry.value)) {
        planUpdates[entry.key] = current.edit(entry.value);
      }
    }
    for (final entry in planUpdates.entries) {
      await planStore.write(entry.key, entry.value);
    }
    for (final entry in updates.entries) {
      await store.write(entry.key, entry.value);
    }
    for (final entry in merged.entries) {
      await PassageStore.write(entry.key, entry.value);
    }
    for (final entry in positions.entries) {
      await library.savePosition(entry.key, entry.value);
    }
    if (history case final value?) {
      await (log ?? ListeningLog(library.root)).restoreHistory(value);
    }
    await appearance.update(
      preferences.copyWith(
        timing: appearance.value.timing,
        styleLink: appearance.value.styleLink,
      ),
    );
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
