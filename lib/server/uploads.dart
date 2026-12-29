import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'auth.dart';
import 'library_index.dart';

class UploadFailure implements Exception {
  final int status;
  final CatalogLimit? limit;
  const UploadFailure(this.status, {this.limit});
}

class _Transfer {
  final String owner, digest;
  final int size;
  final File file;
  DateTime updated = DateTime.now().toUtc();
  _Transfer(this.owner, this.digest, this.size, this.file);
}

/// One resumable transfer per personal library. No file names from the wire.
class Uploads {
  static const maxChunk = 4 * 1024 * 1024;
  final LibraryIndex index;
  final Directory folder;
  bool _busy = false;
  Timer? _expiry;
  _Transfer? _pending;
  Uploads(this.index, this.folder);

  static Future<Directory?> prepare(Directory state, bool enabled) async {
    final folder = Directory(p.join(state.path, 'uploads'));
    if (!enabled && !await folder.exists()) return null;
    await folder.create();
    if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(await folder.resolveSymbolicLinks(), folder.path)) {
      throw const FormatException('Invalid uploads directory');
    }
    return folder;
  }

  static const retention = Duration(hours: 24);
  static const reserved = Duration(minutes: 30);
  File get _checkpoint => File(p.join(folder.path, '.dobooks-resume.json'));
  File get _partial => File(p.join(folder.path, '.dobooks-partial'));
  Future<void> _save(_Transfer transfer, int offset) async {
    final now = DateTime.now().toUtc();
    await privateAtomicWrite(
      _checkpoint,
      jsonEncode({
        'owner': transfer.owner,
        'sha256': transfer.digest,
        'bytes': transfer.size,
        'offset': offset,
        'updated': now.millisecondsSinceEpoch,
      }),
    );
    transfer.updated = now;
  }

  // Only flushed chunks with a committed checkpoint are resumable. A crash
  // during the following request may leave an unacknowledged suffix.
  Future<void> restore() async {
    final file = _partial, meta = _checkpoint;
    for (final path in [file.path, meta.path]) {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) {
        throw const FormatException('Unexpected upload staging entry.');
      }
    }
    if (!await file.exists() ||
        !await meta.exists() ||
        await meta.length() > 4096) {
      await close();
      return;
    }
    try {
      final row = jsonDecode(await meta.readAsString());
      if (row is! Map) throw const FormatException();
      final digest = row['sha256'],
          owner = row['owner'],
          size = row['bytes'],
          offset = row['offset'],
          time = row['updated'];
      final hex = RegExp(r'^[0-9a-f]{64}$');
      if (digest is! String ||
          owner is! String ||
          !hex.hasMatch(owner) ||
          !hex.hasMatch(digest) ||
          time is! int ||
          size is! int ||
          size <= 0 ||
          size > min(index.limits.packageBytes, 8 * 1024 * 1024 * 1024) ||
          offset is! int ||
          offset <= 0 ||
          offset > size ||
          offset > await file.length()) {
        throw const FormatException();
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      if (time > now || now - time >= retention.inMilliseconds) {
        throw const FormatException();
      }
      if (await file.length() != offset) {
        final out = await file.open(mode: FileMode.append);
        try {
          await out.truncate(offset);
          await out.flush();
        } finally {
          await out.close();
        }
      }
      _pending = _Transfer(owner, digest, size, file)
        ..updated = DateTime.fromMillisecondsSinceEpoch(time, isUtc: true);
      _schedule();
    } on FormatException {
      await close();
    }
  }

  void _schedule() {
    _expiry?.cancel();
    final pending = _pending;
    if (pending != null) {
      _expiry = Timer(
        pending.updated.add(retention).difference(DateTime.now()),
        _expire,
      );
    }
  }

  void suspend() {
    _expiry?.cancel();
  }

  Future<void> close() async {
    suspend();
    for (final f in [_partial, _checkpoint]) {
      if (await FileSystemEntity.type(f.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await f.delete();
      }
    }
    _pending = null;
  }

  Future<void> _expire() async {
    if (_busy) return;
    _busy = true;
    try {
      await close();
    } on FileSystemException {
      _expiry = Timer(const Duration(minutes: 5), _expire);
    } finally {
      _busy = false;
    }
  }

  Future<Map<String, dynamic>> handle(
    HttpRequest request,
    String digest,
    bool Function() authorized,
  ) async {
    if (_busy) throw const UploadFailure(423);
    _busy = true;
    _expiry?.cancel();
    try {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
        throw const UploadFailure(400);
      }
      final owner = sha256
          .convert(utf8.encode(request.headers.value('authorization')!))
          .toString();
      final size =
          int.tryParse(request.headers.value('x-dobooks-size') ?? '') ?? 0;
      if (size <= 0 ||
          size > min(index.limits.packageBytes, 8 * 1024 * 1024 * 1024)) {
        throw const UploadFailure(413);
      }
      if (request.method != 'PUT' &&
          (request.contentLength > 0 ||
              request.headers.chunkedTransferEncoding)) {
        throw const UploadFailure(400);
      }
      if (request.method == 'GET') {
        await index.refresh();
        if (index.books.any((entry) => entry.revision == digest)) {
          return {'published': true};
        }
      }
      var current = _pending;
      if (current != null &&
          DateTime.now().difference(current.updated) >= retention) {
        await close();
        current = null;
      }
      if (current != null && current.owner != owner) {
        if (DateTime.now().difference(current.updated) < reserved) {
          throw const UploadFailure(423);
        }
        if (request.method == 'GET') {
          return {'offset': 0};
        }
        if (request.method != 'PUT' ||
            request.headers.value('x-dobooks-offset') != '0' ||
            request.contentLength <= 0 ||
            request.contentLength > min(size, maxChunk)) {
          throw const UploadFailure(423);
        }
        await close();
        current = null;
      }
      if (current != null &&
          (current.digest != digest || current.size != size)) {
        if (request.method == 'GET') return {'offset': 0};
        if (request.method != 'PUT' ||
            request.headers.value('x-dobooks-offset') != '0') {
          throw const UploadFailure(409);
        }
        await close();
        current = null;
      }
      final offset = current == null ? 0 : await current.file.length();
      switch (request.method) {
        case 'GET':
          return {'offset': offset};
        case 'DELETE':
          await close();
          return {'offset': 0};
        case 'PUT':
          final length = request.contentLength;
          if (int.tryParse(request.headers.value('x-dobooks-offset') ?? '') !=
              offset) {
            throw const UploadFailure(409);
          }
          if (length < 1 || length > maxChunk || offset + length > size) {
            throw const UploadFailure(413);
          }
          if (current == null) {
            await reserveUploadSpace(folder, size * 2);
            final file = _partial;
            await file.create(exclusive: true);
            current = _pending = _Transfer(owner, digest, size, file);
          }
          final output = await current.file.open(mode: FileMode.append);
          try {
            var received = 0;
            final deadline = DateTime.now().add(const Duration(minutes: 3));
            await for (final chunk in request.timeout(
              const Duration(seconds: 30),
            )) {
              if (!authorized()) throw const UploadFailure(401);
              if (DateTime.now().isAfter(deadline)) {
                throw TimeoutException('Transfer');
              }
              received += chunk.length;
              if (received > length) throw const UploadFailure(413);
              await output.writeFrom(chunk);
            }
            if (received != length) throw const UploadFailure(400);
            await output.flush();
            await _save(current, offset + length);
          } catch (_) {
            await output.truncate(offset);
            rethrow;
          } finally {
            await output.close();
          }
          return {'offset': offset + length};
        case 'POST':
          if (current == null || offset != size) throw const UploadFailure(409);
          await reserveUploadSpace(folder, size);
          try {
            final book = await index.publish(current.file, digest, authorized);
            _pending = null;
            // Publication already succeeded. A stale receipt without its staging
            // file is harmless and will be reclaimed on startup.
            try {
              if (await _checkpoint.exists()) await _checkpoint.delete();
            } on FileSystemException {
              /* Reclaim on restart. */
            }
            return {'published': true, 'revision': book.revision};
          } on CatalogLimit catch (limit) {
            // Keep the verified chunks so a retry can commit after space
            // has been freed. Normal expiration and ownership still apply.
            throw UploadFailure(507, limit: limit);
          } on FileSystemException {
            throw const UploadFailure(507);
          } on UploadConflict {
            await close();
            throw const UploadFailure(409);
          } on UploadSpace {
            rethrow;
          } catch (_) {
            await close();
            throw const UploadFailure(422);
          }
        default:
          throw const UploadFailure(405);
      }
    } on UploadSpace {
      throw const UploadFailure(507);
    } on FileSystemException {
      throw const UploadFailure(507);
    } finally {
      _busy = false;
      _schedule();
    }
  }
}
