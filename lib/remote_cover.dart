import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'book.dart';
import 'library.dart';
import 'remote_media.dart';
import 'remote_models.dart';

/// Optional artwork never downloads audio or changes offline-book availability.
/// One transfer at a time; encoded covers are capped at 8 MiB, cache at 32 MiB.
class RemoteCoverCache {
  static const maximumBytes = 8 * 1024 * 1024;
  static const budgetBytes = 32 * 1024 * 1024;
  static final _activeParts = <String>{};
  static final _coverName = RegExp(r'^[a-f0-9]{64}\.cover$');
  static final _partName = RegExp(r'^\.[a-f0-9]{64}\.[a-zA-Z0-9_-]{43}\.part$');
  final BookLibrary library;
  Future<void> _queue = Future.value();
  HttpClient? _client;
  bool _closed = false;
  RemoteCoverCache(this.library);

  Future<File?> load(RemoteServerConfig server, RemoteBookEntry entry) {
    if (_closed || entry.coverPath == null) return Future.value(null);
    final operation = _queue.then((_) => _load(server, entry));
    _queue = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  Future<File?> _load(RemoteServerConfig server, RemoteBookEntry entry) async {
    if (_closed) return null;
    File? partial;
    HttpClient? client;
    try {
      final directory = Directory(
        p.join(library.root.parent.path, 'remote-library', 'covers'),
      );
      await directory.create(recursive: true);
      final key = crypto.sha256
          .convert(
            utf8.encode(
              '${server.serverId}/${entry.id}/${entry.revision}/${entry.coverPath}',
            ),
          )
          .toString();
      final target = File(p.join(directory.path, '$key.cover'));
      if (await FileSystemEntity.type(target.path, followLinks: false) ==
          FileSystemEntityType.file) {
        final size = await target.length();
        if (size > 0 && size <= maximumBytes) return target;
        await target.delete();
      }
      if (await library.freeBytes() < maximumBytes + importReserveBytes ||
          _closed) {
        return null;
      }
      await _trim(directory);
      client = RemoteTransport.client();
      _client = client;
      final response = await RemoteTransport.request(client, server, [
        'v1',
        'books',
        entry.id,
        entry.revision,
        'assets',
        ...safeBookPath(entry.coverPath!).split('/'),
      ]);
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength <= 0 ||
          response.contentLength > maximumBytes ||
          response.headers.value(HttpHeaders.etagHeader) !=
              '"${entry.revision}"') {
        return null;
      }
      partial = File(p.join(directory.path, '.$key.${remoteNonce()}.part'));
      _activeParts.add(partial.path);
      final sink = partial.openWrite();
      var received = 0;
      Stream<List<int>> chunks() async* {
        await for (final chunk in response.timeout(
          const Duration(seconds: 15),
        )) {
          received += chunk.length;
          if (_closed ||
              received > response.contentLength ||
              received > maximumBytes) {
            throw const FileSystemException('Cover transfer interrupted.');
          }
          yield chunk;
        }
      }

      try {
        await sink.addStream(chunks());
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (_closed ||
          received != response.contentLength ||
          await partial.length() != received) {
        return null;
      }
      await partial.rename(target.path);
      return target;
    } catch (_) {
      // Artwork is optional. The reader/download path reports its own errors;
      // no raw endpoint, bearer credential or sensitive native URL is logged.
      return null;
    } finally {
      client?.close(force: true);
      if (identical(_client, client)) _client = null;
      if (partial != null) _activeParts.remove(partial.path);
      if (partial != null && await partial.exists()) await partial.delete();
    }
  }

  Future<void> _trim(Directory directory) async {
    final files = <({File file, FileStat stat})>[];
    var bytes = 0;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (_partName.hasMatch(name) && !_activeParts.contains(entity.path)) {
        await entity.delete();
        continue;
      }
      if (!_coverName.hasMatch(name)) continue;
      final stat = await entity.stat();
      files.add((file: entity, stat: stat));
      bytes += stat.size;
    }
    files.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    var remaining = files.length;
    for (final item in files) {
      if (bytes + maximumBytes <= budgetBytes && remaining < 128) break;
      await item.file.delete();
      bytes -= item.stat.size;
      remaining--;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client?.close(force: true);
    await _queue;
  }
}
