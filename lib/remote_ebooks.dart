part of 'remote_library.dart';

String _pairKey(String id) => crypto.sha256.convert(utf8.encode(id)).toString();
String _ebookKey(RemoteServerConfig server, RemoteBookEntry entry) {
  final key = crypto.sha256.convert(
    utf8.encode(
      jsonEncode([
        server.serverId,
        entry.id,
        entry.revision,
        entry.syncManifest,
      ]),
    ),
  );
  return '${_pairKey(server.id)}-$key';
}

extension EbookStorage on RemoteLibrary {
  Directory get _ebooks => Directory(p.join(_directory.path, 'ebooks'));
  String _pinPath(String key) => p.join(_ebooks.path, key);
  File get _allFile => File(p.join(_ebooks.path, 'keep-all'));
  bool hasEbook(RemoteServerConfig server, RemoteBookEntry entry) =>
      _pins.containsKey(_ebookKey(server, entry));
  bool savingEbook(RemoteServerConfig server, RemoteBookEntry entry) =>
      _saving.containsKey(_ebookKey(server, entry));
  int storedBytes(RemoteServerConfig server, RemoteBookEntry entry) =>
      _pins[_ebookKey(server, entry)] ?? 0;
  Future<bool> cachedText(
    RemoteServerConfig server,
    RemoteBookEntry entry,
  ) async {
    final key = _ebookKey(server, entry);
    if (_pins.containsKey(key)) return true;
    for (final ext in ['idx', 'json']) {
      if (await File(p.join(_directory.path, 'index', '$key.$ext')).exists()) {
        return true;
      }
    }
    return false;
  }

  bool queuedEbook(RemoteServerConfig server, RemoteBookEntry entry) =>
      _requested.contains(_ebookKey(server, entry));
  File _request(String key) => File(p.join(_ebooks.path, '$key.request'));
  Future<void> _dequeue(String key) async {
    final marker = _request(key);
    if (await marker.exists()) await marker.delete();
    _requested.remove(key);
    _failedEbooks.remove(key);
  }

  File? savedCover(RemoteServerConfig server, RemoteBookEntry entry) {
    final path = entry.coverPath;
    if (path == null || !hasEbook(server, entry)) return null;
    return File(
      p.joinAll([
        _pinPath(_ebookKey(server, entry)),
        'assets',
        ...safeBookPath(path).split('/'),
      ]),
    );
  }

  bool get activeStorage => _saving.isNotEmpty || _warming;
  Future<void> setKeepEbooks(bool value) async {
    _ensureOpen();
    if (value) {
      await _ebooks.create(recursive: true);
      await _allFile.writeAsString('1', flush: true);
    } else if (await _allFile.exists()) {
      await _allFile.delete();
    }
    _keepEbooks = value;
    if (!_closed) _storageChanged();
  }

  Future<void> _restoreEbooks() async {
    if (!await _ebooks.exists()) return;
    _keepEbooks = await _allFile.exists();
    await for (final dir in _ebooks.list(followLinks: false)) {
      final key = p.basename(dir.path);
      if (dir is File &&
          RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}\.request$').hasMatch(key)) {
        _requested.add(p.basenameWithoutExtension(key));
      }
      if (dir is! Directory) continue;
      if (RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}\.[a-zA-Z0-9_-]{43}\.part$')
          .hasMatch(key)) {
        // Only old unfinished, app-created jobs. A second window can be active.
        if ((await dir.stat()).modified.isBefore(
          DateTime.now().subtract(const Duration(days: 1)),
        )) {
          try {
            await dir.delete(recursive: true);
          } on FileSystemException {
            /* Still in use. */
          }
        }
        continue;
      }
      if (!RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}$').hasMatch(key)) continue;
      try {
        final marker = File(p.join(dir.path, 'size'));
        if (await marker.length() > 24) continue;
        final bytes = int.tryParse(await marker.readAsString());
        if (bytes != null && bytes > 0) _pins[key] = bytes;
      } on FileSystemException {
        /* Ignore incomplete downloads. */
      }
    }
  }

  Future<void> _forgetEbooks(String id) async {
    final prefix = '${_pairKey(id)}-';
    for (final key in _pins.keys.where((k) => k.startsWith(prefix)).toList()) {
      await _dropPin(key);
    }
    for (final key in _requested.where((k) => k.startsWith(prefix)).toList()) {
      await _dequeue(key);
    }
    _failedEbooks.removeWhere((k) => k.startsWith(prefix));
  }

  Future<void> _dropPin(String key) async {
    final dir = Directory(_pinPath(key));
    if (await dir.exists()) await dir.delete(recursive: true);
    _pins.remove(key);
    _failedEbooks.remove(key);
  }

  Future<void> removeEbook(RemoteServerConfig server, RemoteBookEntry entry) =>
      _safe(() async {
        final key = _ebookKey(server, entry);
        if (_saving.containsKey(key)) {
          throw const RemoteLibraryException(
            'busy',
            'An ebook is downloading.',
          );
        }
        if (_pins.containsKey(key)) await _dropPin(key);
        await _dequeue(key);
        if (!_closed) _storageChanged();
      });
  Future<void> saveEbook(
    RemoteServerConfig server,
    RemoteBookEntry entry, {
    ReaderBook? local,
    bool automatic = false,
  }) async {
    _ensureOpen();
    final key = _ebookKey(server, entry);
    if (!entry.format.text) {
      throw const RemoteLibraryException(
        'audio',
        'This audiobook has no ebook.',
      );
    }
    if (_pins.containsKey(key)) return;
    final running = _saving[key];
    if (running != null) return running;
    final job = _safe(() async {
      if (!automatic && local == null && _paired(server, entry)) {
        await _ebooks.create(recursive: true);
        await _request(key).writeAsString('1', flush: true);
        _requested.add(key);
      }
      await _saveText(server, entry, key, local);
      await _dequeue(key);
    });
    _saving[key] = job;
    _storageChanged();
    try {
      await job;
      _failedEbooks.remove(key);
    } catch (_) {
      if (!_closed) _failedEbooks.add(key);
      rethrow;
    } finally {
      _saving.remove(key);
      if (!_closed) _storageChanged();
    }
  }

  bool _paired(RemoteServerConfig s, RemoteBookEntry e) =>
      !_closed &&
      _servers.any(
        (c) => c.id == s.id && c.serverId == s.serverId && c.token == s.token,
      ) &&
      cachedBooks(s.id).any((b) => b.id == e.id && b.revision == e.revision);
  Future<void> _saveText(
    RemoteServerConfig s,
    RemoteBookEntry e,
    String key,
    ReaderBook? local,
  ) async {
    void check() {
      if (!_paired(s, e)) {
        throw const RemoteLibraryException(
          'revision',
          'Refresh the library before downloading this book.',
        );
      }
    }

    check();
    if (local != null &&
        (local.id != e.id ||
            e.syncManifest == null ||
            await RemoteLibrary.manifestHash(local) != e.syncManifest)) {
      throw const RemoteLibraryException('edition', 'Different local edition.');
    }
    final book = local ?? await indexBook(s, e);
    final packed = await compute(ReadingIndex.encode, book);
    final root = Directory(_pinPath(key));
    final temp = Directory('${root.path}.${remoteNonce()}.part');
    final client = RemoteTransport.client();
    int total = 0;
    try {
      await temp.create(recursive: true);
      if (packed != null) {
        await File(p.join(temp.path, 'edition.idx'))
            .writeAsBytes(packed, flush: true);
        await File(
          p.join(temp.path, 'digest'),
        ).writeAsString(crypto.sha256.convert(packed).toString(), flush: true);
        total = packed.length + 64;
      } else {
        final src = local == null
            ? File(p.join(_directory.path, 'index', '$key.json'))
            : File(p.join(local.directory, 'book.json'));
        final file = await src.copy(p.join(temp.path, 'edition.json'));
        total = await file.length();
      }
      final images = book.blocks
          .map((b) => b.image)
          .whereType<String>()
          .toSet();
      if (local == null && images.isNotEmpty) {
        await RemoteLibrary._identity(client, s);
      }
      for (final image in images) {
        check();
        if (book.tracks.any((t) => t.path == image)) {
          throw const FormatException('Ambiguous media path');
        }
        final segments = safeBookPath(image).split('/');
        final target = File(p.joinAll([temp.path, 'assets', ...segments]));
        await target.parent.create(recursive: true);
        if (local != null) {
          await File(local.resolve(image)).copy(target.path);
        } else {
          final res = await RemoteTransport.request(client, s, [
            'v1',
            'books',
            e.id,
            e.revision,
            'assets',
            ...segments,
          ]);
          if (res.statusCode != 200) throw remoteHttpFailure(res.statusCode);
          if (res.contentLength < 0 ||
              res.contentLength > e.expandedBytes ||
              res.headers.value(HttpHeaders.etagHeader) != '"${e.revision}"') {
            throw const FormatException('Invalid illustration');
          }
          var bytes = 0;
          final sink = target.openWrite();
          try {
            await sink.addStream(
              res.timeout(const Duration(seconds: 30)).map((data) {
                check();
                bytes += data.length;
                if (bytes > res.contentLength) {
                  throw const FormatException('Oversized illustration');
                }
                return data;
              }),
            );
            await sink.flush();
          } finally {
            await sink.close();
          }
          if (bytes != res.contentLength) {
            throw const FormatException('Incomplete illustration');
          }
        }
        total += await target.length();
        if (total > e.expandedBytes + ReadingIndex.maxBytes + 64) {
          throw const FormatException('Oversized ebook');
        }
      }
      await File(p.join(temp.path, 'size'))
          .writeAsString('$total', flush: true);
      await _change(() async {
        check();
        if (await root.exists()) {
          throw const RemoteLibraryException(
            'storage',
            'This edition is already saved.',
          );
        }
        await temp.rename(root.path);
        _pins[key] = total;
      });
    } finally {
      client.close(force: true);
      if (await temp.exists()) await temp.delete(recursive: true);
    }
  }

  Future<int> cacheSize({bool clear = false}) async {
    var size = 0;
    final dir = Directory(p.join(_directory.path, 'index'));
    if (!await dir.exists()) return 0;
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File ||
          !RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}\.(json|idx)$')
              .hasMatch(p.basename(f.path))) {
        continue;
      }
      if (clear) {
        await f.delete();
      } else {
        size += await f.length();
      }
    }
    return size;
  }

  /// Serial and revision-aware. Never start a legacy full-manifest transfer
  /// automatically unless the user has asked to keep all ebooks.
  Future<void> prepareReading({
    bool Function()? allowed,
    Set<String> installed = const {},
    Future<bool> Function()? network,
  }) async {
    if (_warming || _closed) return;
    _warming = true;
    try {
      for (final s in servers) {
        for (final e in cachedBooks(s.id)) {
          if (_closed || allowed?.call() == false) return;
          if (!_paired(s, e) || installed.contains(e.id) || hasEbook(s, e)) {
            continue;
          }
          final key = _ebookKey(s, e);
          try {
            if (e.format.text && (keepEbooks || _requested.contains(key))) {
              if (network != null && !await network()) return;
              await saveEbook(s, e, automatic: true);
            } else if (e.indexHash != null) {
              final f = File(p.join(_directory.path, 'index', '$key.idx'));
              if (!await f.exists() || await f.length() != e.indexBytes) {
                if (network != null && !await network()) return;
                if (!_closed) _storageChanged();
                await indexBook(s, e);
              }
            }
            _failedEbooks.remove(key);
          } catch (_) {
            if (!_closed) _failedEbooks.add(key);
          }
        }
      }
    } finally {
      _warming = false;
      if (!_closed) _storageChanged();
    }
  }
}
