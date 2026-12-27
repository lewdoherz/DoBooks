import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'library.dart';
import 'remote_library.dart';
import 'remote_upload.dart';
import 'standalone.dart';

/// Bind a selection to the saved pairing and endpoint, never to the current
/// default or a display name. Pairing tokens stay in the remote library.
String destinationKey(RemoteServerConfig s) => sha256
    .convert(utf8.encode(jsonEncode([s.id, s.serverId, s.baseUrl])))
    .toString();

enum UploadState {
  queued,
  preparing,
  uploading,
  retrying,
  failed,
  complete,
  cancelled,
}

class UploadTask {
  final String id, target, manifest, title;
  UploadState state = UploadState.queued;
  int attempts = 0;
  bool existed = false;
  String? error;
  UploadTask(this.id, this.target, this.manifest, this.title);
  bool get finished =>
      state == UploadState.complete || state == UploadState.cancelled;
  bool get waiting =>
      state == UploadState.queued || state == UploadState.retrying;
  Map<String, dynamic> toJson() => {
    'id': id,
    'target': target,
    'manifest': manifest,
    'title': title,
    'state': state.name,
    'attempts': attempts,
    'existed': existed,
    'error': error,
  };
  factory UploadTask.read(Map data) {
    final task = UploadTask(
      remoteBookId(data['id']),
      data['target'],
      data['manifest'],
      data['title'],
    );
    final hex = RegExp(r'^[0-9a-f]{64}$');
    if (!hex.hasMatch(task.target) || !hex.hasMatch(task.manifest)) {
      throw const FormatException();
    }
    final saved = UploadState.values.byName(data['state']);
    task.state =
        saved == UploadState.preparing || saved == UploadState.uploading
        ? UploadState.queued
        : saved;
    task.error = data['error'];
    task.attempts = data['attempts'];
    task.existed = data['existed'];
    return task;
  }
}

class _LocalEdition {
  final List<int> manifest;
  final Map<String, File> assets;
  final int bytes;
  _LocalEdition(this.manifest, this.assets, this.bytes);
}

// Never include private progress, receipt files, or unrelated files under
// the book directory. Preserve the original manifest bytes for edition sync.
Future<_LocalEdition> _inspect(String root, String id, String hash) async {
  final dir = p.join(root, remoteBookId(id));
  Future<File> asset(String path) async {
    final file = File(p.joinAll([dir, ...safeBookPath(path).split('/')]));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        !p.equals(
          await file.resolveSymbolicLinks(),
          p.normalize(file.absolute.path),
        )) {
      throw const FormatException('A book file is missing or linked.');
    }
    return file;
  }

  final file = await asset('book.json');
  if (await file.length() > 64 * 1024 * 1024) {
    throw const FormatException();
  }
  final bytes = await file.readAsBytes();
  if (sha256.convert(bytes).toString() != hash) {
    throw const FormatException('Edition changed.');
  }
  final book = ReaderBook.fromJson(jsonDecode(utf8.decode(bytes)), dir);
  if (book.id != id) {
    throw const FormatException('Edition changed.');
  }
  final assets = <String, File>{};
  var size = bytes.length;
  for (final name in {
    ...book.tracks.map((t) => t.path),
    ...book.blocks.map((b) => b.image).nonNulls,
  }) {
    final f = await asset(name);
    size += await f.length();
    assets[name] = f;
  }
  return _LocalEdition(bytes, assets, size);
}

Future<int> _measure(String root, String id, String hash) =>
    Isolate.run(() async => (await _inspect(root, id, hash)).bytes);
Future<void> _pack(String root, String id, String hash, File output) =>
    Isolate.run(() async {
      final edition = await _inspect(root, id, hash);
      await writePortableBook(
        output,
        jsonDecode(utf8.decode(edition.manifest)),
        edition.assets,
        originalManifest: edition.manifest,
      );
    });

class TransferQueue extends ChangeNotifier {
  final BookLibrary library;
  final VoidCallback? onPublished;
  final List<UploadTask> jobs = [];
  final Duration retryBase;
  TransferQueue(
    this.library, {
    this.onPublished,
    this.retryBase = const Duration(seconds: 10),
  });
  RemoteLibrary? _remote;
  RemoteUpload? operation;
  UploadTask? active;
  bool _disposed = false, _running = false, paused = false, _ready = false;
  String? storageError;
  Timer? _timer;
  Future<void>? _loading;
  Future<void> _writer = Future.value();
  Directory get _dir =>
      Directory(p.join(library.root.parent.path, 'transfers'));
  File get _state => File(p.join(_dir.path, 'uploads.json'));
  File get _package => File(p.join(_dir.path, 'outgoing.abook'));
  bool get busy => _running;
  bool get available => _ready && storageError == null;
  int get outstanding => jobs.where((j) => !j.finished).length;
  int get failed => jobs.where((j) => j.state == UploadState.failed).length;
  RemoteServerConfig? server(String key) =>
      _remote?.servers.where((s) => destinationKey(s) == key).firstOrNull;
  bool contains(String id, String key) =>
      jobs.any((j) => j.id == id && j.target == key && !j.finished);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    operation?.cancel();
    super.dispose();
  }

  Future<void> load() => _loading ??= _restore();
  Future<void> attach(RemoteLibrary remote) async {
    await load();
    if (_disposed) return;
    _remote = remote;
    _start();
  }

  Future<void> _restore() async {
    try {
      if (await _state.exists()) {
        final data = jsonDecode(await _state.readAsString());
        if (data['version'] != 1) {
          throw const FormatException();
        }
        final restored = (data['jobs'] as List)
            .cast<Map>()
            .map(UploadTask.read)
            .toList();
        paused = data['paused'];
        jobs.addAll(restored);
      }
      if (await _package.exists()) {
        await _package.delete();
      }
      _ready = true;
    } catch (_) {
      storageError = 'Could not open the upload queue. Its saved state has been preserved.';
    }
    _notify();
  }

  Future<void> _save() {
    if (!_ready || _disposed) return Future.value();
    final json = jsonEncode({'version': 1, 'paused': paused, 'jobs': jobs});
    final save = _writer = _writer.then((_) async {
      try {
        await _dir.create(recursive: true);
        final tmp = File('${_state.path}.tmp');
        await tmp.writeAsString(json, flush: true);
        await tmp.rename(_state.path);
        storageError = null;
      } catch (_) {
        storageError = 'Could not save uploads. Check free space and retry.';
      }
      _notify();
    });
    _notify();
    return save;
  }

  Future<void> persist() async {
    await _save();
    _start();
  }

  Future<void> enqueueInstalled(String key, String id) async {
    final book = await ReaderBook.load(
      p.join(library.root.path, remoteBookId(id)),
    );
    if (book.id != id) {
      throw const FormatException('Check the installed edition.');
    }
    await enqueue(key, [book]);
  }

  Future<int> enqueue(String key, Iterable<ReaderBook> books) async {
    await load();
    if (!_ready || _disposed) {
      throw const FileSystemException('Upload queue unavailable.');
    }
    final batch = <UploadTask>[];
    for (final book in books) {
      if (book.isRemote ||
          !p.equals(
            p.normalize(book.directory),
            p.join(library.root.path, remoteBookId(book.id)),
          )) {
        throw const FormatException('Choose an installed book.');
      }
      if (!contains(book.id, key)) {
        batch.add(
          UploadTask(
            book.id,
            key,
            await RemoteLibrary.manifestHash(book),
            book.title,
          ),
        );
      }
    }
    var added = 0;
    for (final task in batch) {
      if (!contains(task.id, key)) {
        jobs.add(task);
        added++;
      }
    }
    await persist();
    if (storageError != null) {
      throw FileSystemException(storageError!);
    }
    return added;
  }

  Future<void> setPaused(bool value) async {
    paused = value;
    _timer?.cancel();
    if (value) {
      operation?.cancel();
    }
    await persist();
  }

  Future<void> cancel(UploadTask job) async {
    if (job.finished || (active == job && operation?.committing == true)) {
      return;
    }
    job.state = UploadState.cancelled;
    if (active == job) {
      operation?.cancel();
    }
    _timer?.cancel();
    await persist();
  }

  Future<void> retry(UploadTask job) async {
    if (job.finished || job == active) return;
    job.state = UploadState.queued;
    job.error = null;
    job.attempts = 0;
    _timer?.cancel();
    await persist();
  }

  Future<void> clear() async {
    jobs.removeWhere((j) => j.finished && j != active);
    await _save();
  }

  void _start() {
    if (!_ready ||
        _disposed ||
        _remote == null ||
        paused ||
        storageError != null ||
        _running ||
        _timer?.isActive == true) {
      return;
    }
    _running = true;
    unawaited(_drain(_remote!));
  }

  bool _stop(UploadTask job) =>
      _disposed || paused || job.state == UploadState.cancelled;
  Future<void> _drain(RemoteLibrary remote) async {
    try {
      while (!_disposed && !paused && available) {
        final job = jobs.where((j) => j.waiting).firstOrNull;
        if (job == null) break;
        active = job;
        job.state = UploadState.preparing;
        job.error = null;
        await _save();
        if (!available) {
          job.state = UploadState.queued;
          break;
        }
        var retryLater = false;
        try {
          if (!_stop(job)) {
            await _send(remote, job);
          }
        } catch (e) {
          if (!_stop(job)) {
            job.state = UploadState.failed;
            if (e is RemoteLibraryException) {
              job.error = e.message;
              if (['busy', 'network', 'upload-cancelled'].contains(e.code) &&
                  job.attempts < 4) {
                job.attempts++;
                job.state = UploadState.retrying;
                retryLater = true;
              }
            } else if (e is FileSystemException) {
              job.error =
                  'Check available space and the installed copy, then retry.';
            } else {
              job.error = 'Book files changed or are unavailable. Check this edition before uploading.';
            }
          }
        } finally {
          if (!job.finished &&
              job.state != UploadState.failed &&
              job.state != UploadState.retrying) {
            job.state = UploadState.queued;
          }
          operation = null;
          active = null;
          try {
            if (await _package.exists()) {
              await _package.delete();
            }
          } on FileSystemException {
            /* Startup retries cleanup. */
          }
          await _save();
        }
        if (retryLater &&
            job.state == UploadState.retrying &&
            !paused &&
            !_disposed) {
          _timer = Timer(retryBase * (1 << (job.attempts - 1)), _start);
          break;
        }
      }
    } finally {
      _running = false;
      active = null;
      _notify();
    }
  }

  Future<void> _send(RemoteLibrary remote, UploadTask job) async {
    final dest = server(job.target);
    if (dest == null) {
      throw const RemoteLibraryException(
        'configuration',
        'The selected library is no longer paired. Choose a destination again.',
      );
    }
    final entries = await remote.refresh(dest);
    if (_stop(job)) return;
    final existing = entries.where((b) => b.id == job.id).firstOrNull;
    if (existing != null) {
      if (existing.syncManifest != job.manifest) {
        throw const RemoteLibraryException(
          'edition',
          'This ID belongs to another or unverified edition. Nothing was overwritten.',
        );
      }
      job.existed = true;
    } else {
      if (!remote.canUpload(dest)) {
        throw const RemoteLibraryException(
          'upload',
          'Uploads are disabled on this library.',
        );
      }
      if (remote.upload != null) {
        throw const RemoteLibraryException(
          'busy',
          'Waiting for the current upload.',
        );
      }
      final root = library.root.path;
      final size = await _measure(root, job.id, job.manifest);
      if (await library.freeBytes() < size + importReserveBytes) {
        throw const FileSystemException('Storage');
      }
      if (_stop(job)) return;
      await _pack(root, job.id, job.manifest, _package);
      if (_stop(job)) return;
      job.state = UploadState.uploading;
      job.existed = !await remote.uploadBook(
        dest,
        _package,
        started: (op) {
          operation = op;
          _notify();
        },
      );
      final published = remote
          .cachedBooks(dest.id)
          .where((b) => b.id == job.id)
          .firstOrNull;
      if (published == null ||
          published.revision != operation?.digestSent ||
          (published.syncManifest != null &&
              published.syncManifest != job.manifest)) {
        throw const RemoteLibraryException(
          'edition',
          'Cannot verify the uploaded edition. Refresh the library before retrying.',
        );
      }
    }
    job.state = UploadState.complete;
    if (!_disposed) {
      onPublished?.call();
    }
  }
}
