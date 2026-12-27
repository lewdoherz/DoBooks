import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'import_planner.dart';
import 'library.dart';
import 'standalone.dart';

enum ImportStatus { ready, review, waiting, running, failed, done, cancelled }

class ImportJob {
  ImportGroup group;
  ImportStatus status;
  String? error, bookId, destination, watchRoot;
  bool duplicate = false;
  ImportJob(this.group, this.status);
  bool get finished =>
      status == ImportStatus.done || status == ImportStatus.cancelled;
  bool get editable =>
      status == ImportStatus.ready || status == ImportStatus.review;
  Map<String, dynamic> toJson() => {
    'files': group.files,
    'title': group.title,
    'review': group.review,
    'status': status.name,
    'error': error,
    'bookId': bookId,
    'destination': destination,
    'watchRoot': watchRoot,
    'duplicate': duplicate,
  };
  factory ImportJob.fromJson(Map row) {
    final files = (row['files'] as List)
        .cast<List>()
        .map(ImportFile.fromJson)
        .toList();
    if (files.isEmpty || files.any((f) => !f.supported)) {
      throw const FormatException('Invalid file list');
    }
    final status = ImportStatus.values.byName(row['status']);
    return ImportJob(
        ImportGroup(files, row['title'], review: row['review']),
        status == ImportStatus.running ? ImportStatus.waiting : status,
      )
      ..error = row['error']
      ..bookId = row['bookId']
      ..destination = row['destination']
      ..watchRoot = row['watchRoot']
      ..duplicate = row['duplicate'] == true;
  }
}

Future<List<ImportGroup>> _group(
  List<ImportFile> files,
  bool picked,
  bool explicit,
) => Isolate.run(() => planImports(files, picked: picked, explicit: explicit));
Future<List<ImportFile>> _scan(List<String> paths, String skip) =>
    Isolate.run(() => scanSources(paths, skip));
Future<void> _check(List<ImportFile> files) => Isolate.run(() {
  for (final f in files) {
    if (!f.current) {
      throw FileSystemException(
        'Source changed or missing. Scan again.',
        f.name,
      );
    }
  }
});

class ImportQueue extends ChangeNotifier {
  final BookLibrary library;
  final VoidCallback? onImported;
  final ValueChanged<String>? onNewBook;
  final Future<void> Function(String key, String id)? publish;
  final Map<String, String> publishing = {};
  final List<ImportJob> jobs = [];
  final List<String> folders = [];
  final Map<String, String> folderStatus = {};
  final Map<String, String> _seen = {};
  final Map<String, ({DateTime since, Map<String, String> stamps})> _samples =
      {};
  final Duration quiet;
  final DateTime Function() _now;
  bool paused = false,
      scanning = false,
      _closed = false,
      _working = false,
      _loaded = false;
  String? message, storageError;
  bool _unreadable = false;
  Timer? _timer;
  Future<void> _writing = Future.value();
  Future<void>? _loading;
  ImportJob? _active;
  ImportQueue(
    this.library, {
    this.onImported,
    this.onNewBook,
    this.publish,
    this.quiet = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;
  Directory get _home => Directory(p.join(library.root.parent.path, 'imports'));
  File get _state => File(p.join(_home.path, 'queue.json'));
  Directory get _inbox => Directory(p.join(_home.path, 'inbox'));
  bool get available => _loaded && !_unreadable;
  int count(ImportStatus s) => jobs.where((j) => j.status == s).length;
  int get pending => count(ImportStatus.waiting) + count(ImportStatus.running);
  int get attention =>
      count(ImportStatus.review) +
      count(ImportStatus.failed) +
      count(ImportStatus.ready);
  bool get working => _working;
  void _notify() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }

  Future<void> load({bool automatic = true}) =>
      _loading ??= _restore(automatic);
  Future<void> _restore(bool automatic) async {
    try {
      if (await _state.exists()) {
        final data = jsonDecode(await _state.readAsString());
        if (data['version'] != 1) {
          throw const FormatException('Unknown queue version');
        }
        jobs.addAll((data['jobs'] as List).cast<Map>().map(ImportJob.fromJson));
        folders.addAll((data['folders'] as List).cast<String>());
        publishing.addAll(Map<String, String>.from(data['publishing'] ?? {}));
        _seen.addAll(Map<String, String>.from(data['seen']));
        paused = data['paused'] == true;
      }
      if (Platform.isAndroid) await _cleanInbox();
      _loaded = true;
    } catch (_) {
      _unreadable = true;
      storageError = 'Could not read the import queue. The saved file has been left intact.';
    }
    _notify();
    if (!available || _closed) return;

    if (automatic && Platform.isWindows) {
      _timer = Timer.periodic(quiet, (_) => unawaited(scanWatched()));
      unawaited(scanWatched());
    }
    _start();
  }

  // Persist every transition in order. No work starts before its snapshot has
  // reached disk. A crash after installation safely rechecks the existing ID.
  Future<void> _save() {
    if (!available || _closed) return Future.value();
    final json = jsonEncode({
      'version': 1,
      'paused': paused,
      'jobs': jobs,
      'folders': folders,
      'publishing': publishing,
      'seen': _seen,
    });
    final future = _writing = _writing.then((_) async {
      try {
        await _home.create(recursive: true);
        final file = File('${_state.path}.tmp');
        await file.writeAsString(json, flush: true);
        await file.rename(_state.path);
        storageError = null;
      } catch (_) {
        storageError = 'Could not save the queue. Free some space and retry.';
      }
      _notify();
    });
    _notify();
    return future;
  }

  Future<void> persist() async {
    await _save();
    _start();
  }

  Completer<void>? _scanFinished;
  Future<void> _duringScan(
    Future<void> Function() body, {
    bool background = false,
  }) async {
    while (scanning) {
      if (background) return;
      await _scanFinished!.future;
    }
    if (!available || _closed) return;
    _scanFinished = Completer<void>();
    scanning = true;
    message = null;
    _notify();
    try {
      await body();
    } catch (e) {
      message = e.toString();
    } finally {
      if (Platform.isAndroid && storageError == null) await _cleanInbox();
      scanning = false;
      _scanFinished!.complete();
      _notify();
    }
  }

  Future<void> addPaths(List<String> paths) => _duringScan(() async {
    final files = await _scan(paths, library.root.parent.path);
    final direct = paths.map(pathKey).toSet();
    await _enqueue(files, explicit: files.every((f) => direct.contains(f.key)));
  });
  // Copy provider streams before accepting a batch. Picker grants and cache
  // paths may be gone the next time Android starts the app.
  Future<void> addDocuments(List<BookInput> inputs) => _duringScan(() async {
    if (inputs.length > 10000) {
      throw const FormatException('Choose up to 10,000 files.');
    }
    await _cleaning;
    await _inbox.create(recursive: true);
    final files = <ImportFile>[];
    for (final input in inputs) {
      if (!bookExtensions.any((ext) => input.extension == '.$ext')) continue;
      final name = p
          .basename(input.name)
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
      final dir = await _inbox.createTemp('doc-');
      final target = File(p.join(dir.path, name));
      final source = input.picked;
      final length = source?.lengthSync() ?? await File(input.path!).length();
      if (await library.freeBytes() < length + importReserveBytes) {
        throw const FileSystemException(
          'Free space to stage the selected books.',
        );
      }
      final stream = source == null
          ? File(input.path!).openRead()
          : source.readAsByteStream();
      await stream.cast<List<int>>().pipe(target.openWrite());
      final file = ImportFile.stat(target.path);
      if (length > 0 && file.bytes != length) {
        throw FileSystemException('Incomplete document', name);
      }
      files.add(file);
    }
    await _enqueue(files, picked: true);
  });
  Future<void> _cleaning = Future.value();
  Future<void> _cleanInbox() => _cleaning = _cleaning.then((_) => _sweep());
  Future<void> _sweep() async {
    // Only ever remove our own staging subdirectories. Never trust a path
    // supplied by a picker or deserialized from the queue for deletion.
    try {
      final live = jobs
          .where((j) => !j.finished)
          .expand((j) => j.group.files)
          .map((f) => p.dirname(f.path))
          .toSet();
      if (!await _inbox.exists()) return;
      await for (final entry in _inbox.list(followLinks: false)) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('doc-') &&
            !live.contains(entry.path) &&
            !jobs.any(
              (j) =>
                  (!j.finished || j == _active) &&
                  j.group.files.any((f) => p.dirname(f.path) == entry.path),
            )) {
          await entry.delete(recursive: true);
        }
      }
    } on FileSystemException {
      /* Try again at startup. */
    }
  }

  Future<int> _enqueue(
    List<ImportFile> sources, {
    bool picked = false,
    bool explicit = false,
    String? watch,
  }) async {
    final watched = watch != null;
    final active = {
      for (final j in jobs.where((j) => !j.finished))
        for (final f in j.group.files) f.key: f.stamp,
    };
    bool known(ImportFile f) =>
        active[f.key] == f.stamp || (watched && _seen[f.key] == f.stamp);
    if (sources.every(known)) {
      if (!watched) {
        message = sources.isEmpty
            ? 'No supported books found.'
            : 'These files are already queued.';
      }
      return 0;
    }
    final groups = await _group(sources, picked, picked || explicit);
    if (_closed || (watched && !folders.contains(watch))) return 0;
    var added = 0;
    for (final group in groups) {
      final fresh = group.files.where((f) => !known(f)).toList();
      if (fresh.isEmpty) continue;
      final changed = fresh.any(
        (f) =>
            active.containsKey(f.key) ||
            (_seen.containsKey(f.key) && _seen[f.key] != f.stamp),
      );
      // Keep the full track list visible when a later scan extends an album.
      final warning = changed || fresh.length != group.files.length
          ? 'Source set changed. Review before adding another edition.'
          : group.review;
      jobs.add(
        ImportJob(
          ImportGroup(group.files, group.title, review: warning),
          warning != null
              ? ImportStatus.review
              : watched
              ? ImportStatus.waiting
              : ImportStatus.ready,
        ),
      );
      if (watch != null && warning == null) {
        jobs.last
          ..watchRoot = watch
          ..destination = publishing[watch];
      }
      for (final f in group.files) {
        if (!picked) _seen[f.key] = f.stamp;
      }
      added++;
    }
    if (added > 0) await persist();
    return added;
  }

  Future<void> watch(String path) async {
    if (!Platform.isWindows || !available) return;
    while (scanning) {
      await _scanFinished!.future;
    }
    if (_closed) return;
    final key = pathKey(path);
    final private = pathKey(library.root.parent.path);
    if (key == private ||
        p.isWithin(private, key) ||
        p.isWithin(key, private) ||
        p.dirname(key) == key ||
        folders.any(
          (root) =>
              pathKey(root) == key ||
              p.isWithin(pathKey(root), key) ||
              p.isWithin(key, pathKey(root)),
        )) {
      message = 'Choose a separate book folder outside app storage and other watched folders.';
      _notify();
      return;
    }
    folders.add(p.normalize(p.absolute(path)));
    await _save();
    if (storageError == null) await scanWatched();
  }

  void _detach(String folder) {
    publishing.remove(folder);
    for (final job in jobs.where((j) => !j.finished && j.watchRoot == folder)) {
      job.destination = null;
    }
  }

  Future<void> setPublishing(String folder, String? key) async {
    final existing = folders
        .where((item) => pathKey(item) == pathKey(folder))
        .firstOrNull;
    if (existing == null) return;
    folder = existing;
    _detach(folder);
    if (key != null) publishing[folder] = key;
    await _save();
  }

  Future<void> forget(String folder) async {
    _detach(folder);
    folders.remove(folder);
    _samples.remove(folder);
    folderStatus.remove(folder);
    await _save();
  }

  Future<void> scanWatched() async {
    if (folders.isEmpty || storageError != null) return;
    final previous = message;
    await _duringScan(() async {
      message = previous;
      for (final folder in folders.toList()) {
        if (_closed) break;
        try {
          final sources = await _scan([folder], library.root.parent.path);
          if (!folders.contains(folder)) continue;
          final stamps = {for (final f in sources) f.key: f.stamp};
          final sample = _samples[folder];
          if (sample == null || !mapEquals(sample.stamps, stamps)) {
            _samples[folder] = (since: _now(), stamps: stamps);
            folderStatus[folder] = 'Waiting for files to settle';
          } else if (_now().difference(sample.since) >= quiet) {
            final n = await _enqueue(sources, watch: folder);
            if (folders.contains(folder)) {
              folderStatus[folder] = n == 0
                  ? 'Up to date'
                  : '$n added to Imports';
            }
          }
        } catch (_) {
          _samples.remove(folder);
          if (folders.contains(folder)) {
            folderStatus[folder] = 'Unavailable · will retry';
          }
        }
      }
    }, background: true);
  }

  Future<void> setPaused(bool value) async {
    paused = value;
    await persist();
  }

  Future<void> approveReady({String? destination}) async {
    for (final job in jobs) {
      if (job.status == ImportStatus.ready) {
        job.status = ImportStatus.waiting;
        job.destination = destination;
      }
    }
    await persist();
  }

  Future<void> approve(ImportJob job, {List<ImportFile>? order}) async {
    if ((!job.editable && job.status != ImportStatus.failed) ||
        job.group.pair) {
      return;
    }
    if (order != null) job.group = ImportGroup(order, job.group.title);
    job.status = ImportStatus.waiting;
    job.error = null;
    await persist();
  }

  Future<void> split(ImportJob job) async {
    if (!job.editable || job.group.files.length < 2) return;
    final i = jobs.indexOf(job);
    final files = job.group.files;
    final groups = job.group.pair
        ? [
            ImportGroup([files.first], files.first.stem),
            ImportGroup(files.skip(1).toList(), job.group.title),
          ]
        : [
            for (final f in files) ImportGroup([f], f.stem),
          ];
    jobs.replaceRange(
      i,
      i + 1,
      groups.map((g) => ImportJob(g, ImportStatus.ready)),
    );
    await _save();
  }

  Future<void> combine(
    List<ImportJob> selection,
    List<ImportFile> order,
  ) async {
    if (selection.isEmpty ||
        selection.any(
          (j) =>
              !jobs.contains(j) ||
              !j.editable ||
              !j.group.files.every((f) => f.audio),
        )) {
      return;
    }
    final i = jobs.indexOf(selection.first);
    jobs.removeWhere(selection.contains);
    jobs.insert(
      i,
      ImportJob(
        ImportGroup(order, selection.first.group.title),
        ImportStatus.ready,
      ),
    );
    await _save();
  }

  Future<void> prepared(ImportJob job, String output) async {
    if (!job.editable || !job.group.pair) return;
    final file = ImportFile.stat(output);
    job.group = ImportGroup([file], job.group.title);
    await approve(job);
  }

  Future<void> cancel(ImportJob job) async {
    if (job.finished) return;
    job.status = ImportStatus.cancelled;
    await _save();
    if (!scanning && Platform.isAndroid && storageError == null && !_working) {
      await _cleanInbox();
    }
  }

  Future<void> clearFinished() async {
    jobs.removeWhere((j) => j.finished && _active != j);
    await _save();
  }

  void _start() {
    if (!available || _closed || _working || paused || storageError != null) {
      return;
    }
    _working = true;
    unawaited(_process());
  }

  Future<void> _process() async {
    var completed = 0;
    Set<String>? existing;
    try {
      while (!paused && !_closed && storageError == null) {
        final job = jobs
            .where((j) => j.status == ImportStatus.waiting)
            .firstOrNull;
        if (job == null) break;
        _active = job;
        job.status = ImportStatus.running;
        await _save();
        if (storageError != null) {
          job.status = ImportStatus.waiting;
          break;
        }
        bool stopped() => _closed || job.status == ImportStatus.cancelled;
        if (stopped()) continue;
        final files = job.group.files;
        try {
          if (job.bookId == null) {
            await _check(files);
            existing ??= await library.root
                .list(followLinks: false)
                .where((e) => e is Directory)
                .map((e) => p.basename(e.path))
                .toSet();
            if (stopped()) continue;
            final ReaderBook book;
            if (files.first.ext == '.abook') {
              book = await library.importPackage(
                files.single.path,
                isCancelled: stopped,
                beforeCommit: () => _check(files),
              );
            } else {
              book = await importStandalone(
                library,
                files.map((f) => BookInput.drop(f.path)).toList(),
                isCancelled: stopped,
                beforeInstall: () => _check(files),
              );
            }
            job.bookId = book.id;
            job.duplicate = !existing.add(book.id);
            if (!job.duplicate && !stopped()) onNewBook?.call(book.id);
            job.group = ImportGroup(files, book.title);
            completed++;
            // Write the local installation receipt before handing it to the upload queue.
            if (job.destination != null && !stopped()) await _save();
          }
          if (!stopped()) {
            final key = job.destination;
            if (key != null) {
              if (publish == null || storageError != null) {
                throw const FileSystemException(
                  'Saved locally. Retry to queue the upload.',
                );
              }
              await publish!(key, job.bookId!);
            }
            job.status = ImportStatus.done;
          }
        } catch (e) {
          if (!stopped()) {
            job.status = ImportStatus.failed;
            job.error = e.toString();
          }
        }
        await _save();
        if (completed >= 10 && !_closed) {
          completed = 0;
          onImported?.call();
        }
      }
    } finally {
      _active = null;
      _working = false;
      if (!scanning && Platform.isAndroid && storageError == null) {
        unawaited(_cleanInbox());
      }
      if (completed > 0 && !_closed) onImported?.call();
      _notify();
    }
  }
}
