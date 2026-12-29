import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'branding.dart';
import 'reading_index.dart';
import 'library.dart';
import 'download_info.dart';
import 'remote_cover.dart';
import 'remote_media.dart';
import 'remote_models.dart';
import 'remote_upload.dart';

export 'remote_models.dart';
part 'remote_ebooks.dart';

class RemoteLibrary extends ChangeNotifier {
  final BookLibrary library;
  final Directory _directory;
  final Map<ReaderBook, RemoteMediaBridge> _bridges = {};
  List<RemoteServerConfig> _servers = [];
  Map<String, List<RemoteBookEntry>> _catalogs = {};
  Future<void> _changing = Future.value();
  RemoteUpload? _upload;
  RemoteUpload? get upload => _upload;
  final _listening = <String>{};
  final _activity = <String>{};
  final _styleSupport = <String>{};
  bool canSyncStyles(RemoteServerConfig server) =>
      _styleSupport.contains(server.serverId);
  bool canSyncActivity(RemoteServerConfig server) =>
      _activity.contains(server.serverId);
  bool canSyncListening(RemoteServerConfig server) =>
      _listening.contains(server.serverId);
  final _writable = <String>{};
  final _storage = <String, RemoteStorage>{};
  RemoteStorage? storage(RemoteServerConfig server) => _storage[server.id];
  bool canUpload(RemoteServerConfig server) => _writable.contains(server.id);
  RemoteDownloadStatus? _download;
  HttpClient? _downloadClient;
  Future<ReaderBook>? _downloadFuture;
  bool _cancelled = false;
  bool _closed = false;
  int _playbackGeneration = 0;
  static final Set<String> _activeDownloadRoots = {};
  RemoteCoverCache? _covers;
  RemoteCoverCache get covers => _covers ??= RemoteCoverCache(library);

  RemoteLibrary._(this.library, this._directory);
  final _pins = <String, int>{};
  final _loading = <String, Future<ReaderBook>>{};
  final _saving = <String, Future<void>>{};
  final _failedEbooks = <String>{};
  final _requested = <String>{};
  bool _warming = false;
  bool _keepEbooks = false;
  bool get keepEbooks => _keepEbooks;
  int get ebookBytes => _pins.values.fold(0, (sum, n) => sum + n);
  bool get indexing => _warming;
  void _storageChanged() {
    if (!_closed) notifyListeners();
  }

  int get ebookFailures => _failedEbooks.length;

  static final playbackSource =
      Expando<({RemoteServerConfig server, RemoteBookEntry entry})>();

  static Future<Map<String, dynamic>?> _windowsRoute(Directory root) async {
    if (!Platform.isWindows) return null;
    try {
      final file = File(p.join(root.path, 'windows-route.json'));
      if (await file.exists() && await file.length() <= 4096) {
        final value = jsonDecode(await file.readAsString());
        if (value is Map<String, dynamic>) return value;
      }
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
    return null;
  }

  static String? routeAddress(
    Map<String, dynamic>? route,
    Map<String, dynamic> server,
  ) {
    if (route == null ||
        route['serverId'] != server['serverId'] ||
        route['origin'] != server['baseUrl'] ||
        route['address'] is! String ||
        !(server['baseUrl'] is String &&
            (server['baseUrl'] as String).startsWith('https://'))) {
      return null;
    }
    final ip = InternetAddress.tryParse(route['address'] as String);
    if (ip == null ||
        ip.isLoopback ||
        ip.isMulticast ||
        ip.isLinkLocal ||
        ip.rawAddress.every((b) => b == 0)) {
      return null;
    }
    return ip.address;
  }

  static Future<RemoteLibrary> open(
    BookLibrary library, {
    bool catalogOnly = false,
  }) async {
    final directory = Directory(
      p.join(library.root.parent.path, 'remote-library'),
    );
    final result = RemoteLibrary._(library, directory);
    return result._safe(() async {
      await directory.create(recursive: true);
      final state = File(p.join(directory.path, 'state.json'));
      if (await state.exists()) {
        if (await state.length() > 32 * 1024 * 1024) {
          throw const RemoteLibraryException(
            'storage',
            'Saved remote-library settings are too large.',
          );
        }
        final data =
            jsonDecode(await state.readAsString()) as Map<String, dynamic>;
        if (data['schemaVersion'] != 1) {
          throw const RemoteLibraryException(
            'storage',
            'Unsupported saved remote-library settings.',
          );
        }
        final ids = <String>{};
        final route = await _windowsRoute(directory);
        result._servers = (data['servers'] as List).map((value) {
          final config = RemoteServerConfig.fromJson(
            value as Map<String, dynamic>,
            connectIp: routeAddress(route, value),
          );
          if (!ids.add(config.id)) throw const FormatException();
          return config;
        }).toList();
        final catalogs = data['catalogs'] as Map<String, dynamic>;
        for (final config in result._servers) {
          final raw = catalogs[config.id];
          if (raw != null) result._catalogs[config.id] = _decodeCatalog(raw);
        }
      }
      if (catalogOnly) return result;
      await result._restoreEbooks();
      final downloads = Directory(p.join(directory.path, 'downloads'));
      await downloads.create(recursive: true);
      if (!_activeDownloadRoots.contains(
        p.normalize(library.root.absolute.path),
      )) {
        await result._trimPartials();
        await for (final entry in downloads.list(followLinks: false)) {
          if (entry is Directory &&
              RegExp(r'^download-[a-zA-Z0-9_-]{43}$')
                  .hasMatch(p.basename(entry.path))) {
            await entry.delete(recursive: true);
          }
        }
      }
      return result;
    });
  }

  List<RemoteServerConfig> get servers => List.unmodifiable(_servers);
  RemoteDownloadStatus? get download => _download;
  List<RemoteBookEntry> cachedBooks(String serverId) =>
      List.unmodifiable(_catalogs[serverId] ?? const <RemoteBookEntry>[]);

  void _ensureOpen() {
    if (_closed) {
      throw const RemoteLibraryException('closed', 'Remote library is closed.');
    }
  }

  Future<T> _safe<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on RemoteLibraryException {
      rethrow;
    } on FileSystemException {
      throw const RemoteLibraryException(
        'storage',
        'Cannot read or save this book. Check available storage and permissions.',
      );
    } on FormatException {
      throw const RemoteLibraryException(
        'protocol',
        'Invalid book or server metadata.',
      );
    } catch (_) {
      throw const RemoteLibraryException(
        'network',
        'The operation could not be completed. Check the server connection and try again.',
      );
    }
  }

  static List<RemoteBookEntry> _decodeCatalog(dynamic value) {
    if (value is! List || value.length > 10000) {
      throw const RemoteLibraryException(
        'protocol',
        'Invalid or oversized book catalog.',
      );
    }
    final ids = <String>{};
    return value.map((raw) {
      final entry = RemoteBookEntry.fromJson(raw as Map<String, dynamic>);
      if (!ids.add(entry.id)) {
        throw const RemoteLibraryException(
          'protocol',
          'The server returned conflicting book IDs.',
        );
      }
      return entry;
    }).toList();
  }

  Future<T> _change<T>(Future<T> Function() operation) {
    final result = _changing.then((_) {
      _ensureOpen();
      return operation();
    });
    _changing = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _persist(
    List<RemoteServerConfig> servers,
    Map<String, List<RemoteBookEntry>> catalogs,
  ) async {
    final temporary = File(p.join(_directory.path, 'state.json.tmp'));
    final bytes = utf8.encode(
      jsonEncode({
        'schemaVersion': 1,
        'servers': servers.map((server) => server.toJson()).toList(),
        'catalogs': catalogs.map(
          (id, entries) =>
              MapEntry(id, entries.map((entry) => entry.toJson()).toList()),
        ),
      }),
    );
    if (bytes.length > 32 * 1024 * 1024) {
      throw const RemoteLibraryException(
        'storage',
        'Saved catalogs exceed the cache limit. Remove an unused server before caching more books.',
      );
    }
    await temporary.writeAsBytes(bytes, flush: true);
    // Rename replaces atomically; never delete the previous settings first.
    await temporary.rename(p.join(_directory.path, 'state.json'));
    _servers = servers;
    _catalogs = catalogs;
    if (!_closed) notifyListeners();
  }

  RemoteServerConfig _validateServer(RemoteServerConfig server) =>
      RemoteServerConfig.fromJson(server.toJson(), connectIp: server.connectIp);

  static Future<void> _identity(
    HttpClient client,
    RemoteServerConfig server,
  ) async {
    final info = await RemoteTransport.json(client, server, [
      'v1',
      'info',
    ], authenticated: false);
    if (info['protocol'] != 1) {
      throw const RemoteLibraryException(
        'protocol',
        'This server uses an unsupported protocol.',
      );
    }
    if (info['serverId'] != server.serverId) {
      throw const RemoteLibraryException(
        'identity',
        'The server identity changed. Do not send credentials; verify and pair with the intended server.',
      );
    }
  }

  Future<void> check(RemoteServerConfig server) => _safe(() async {
    _ensureOpen();
    server = _validateServer(server);
    final client = RemoteTransport.client();
    try {
      await _identity(client, server);
      final catalog = await RemoteTransport.json(client, server, [
        'v1',
        'books',
      ]);
      _decodeCatalog(catalog['books']);
    } finally {
      client.close(force: true);
    }
  });

  Future<void> saveServer(RemoteServerConfig config) => _safe(() async {
    _ensureOpen();
    config = _validateServer(config);
    final previous = _servers.where((server) => server.id == config.id);
    if (previous.isNotEmpty && previous.first.serverId != config.serverId) {
      throw const RemoteLibraryException(
        'identity',
        'Editing a saved server cannot change its paired identity. Add a separate server instead.',
      );
    }
    await check(config);
    await _storeConnection(config);
  });

  Future<void> _storeConnection(RemoteServerConfig config) => _change(() async {
    final next = [
      ..._servers.where((server) => server.id != config.id),
      config,
    ];
    await _persist(next, Map.of(_catalogs));
  });

  Future<void> removeServer(String configId) => _safe(
    () => _change(() async {
      final catalogs = Map<String, List<RemoteBookEntry>>.of(_catalogs)
        ..remove(configId);
      await _persist(
        _servers.where((server) => server.id != configId).toList(),
        catalogs,
      );
      _storage.remove(configId);
      _writable.remove(configId);
      await _forgetEbooks(configId);
      await _trimIndex(
        Directory(p.join(_directory.path, 'index')),
        forget: crypto.sha256.convert(utf8.encode(configId)).toString(),
      );
      for (final bridge in _bridges.values.toList()) {
        await bridge.close();
      }
      _bridges.clear();
    }),
  );

  /// One HTTPS invite per device. Reconnecting keeps the existing library
  /// identity and its cached catalog, including any name chosen by the reader.
  Future<RemoteServerConfig> connect(String input) async {
    final invite = LibraryInvite.parse(input);
    final existing = _servers.where(
      (server) =>
          remoteOrigin(server.baseUrl, allowHttp: server.allowHttp) ==
          invite.origin,
    );
    final prior = existing.firstOrNull;
    return pair(
      name: prior?.name ?? invite.origin.host,
      baseUrl: invite.origin.toString(),
      code: invite.code,
      allowHttp: false,
      configId: prior?.id,
      fromInvite: true,
    );
  }

  Future<RemoteServerConfig> pair({
    required String name,
    required String baseUrl,
    required String code,
    required bool allowHttp,
    String? configId,
    bool fromInvite = false,
  }) => _safe(() async {
    _ensureOpen();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const RemoteLibraryException(
        'pairing',
        'Enter the six-digit pairing code shown by the server owner.',
      );
    }
    remoteOrigin(baseUrl, allowHttp: allowHttp);
    remoteText(name, 'server name', limit: 200);
    final id = configId ?? 'server-${remoteNonce()}';
    remoteBookId(id);
    final probe = RemoteServerConfig(
      id: id,
      name: name,
      baseUrl: baseUrl,
      token: 'unpaired',
      serverId: 'unpaired',
      allowHttp: allowHttp,
    );
    final client = RemoteTransport.client();
    try {
      final info = await RemoteTransport.json(client, probe, [
        'v1',
        'info',
      ], authenticated: false);
      if (info['protocol'] != 1) {
        throw const RemoteLibraryException(
          'protocol',
          'This server uses an unsupported protocol.',
        );
      }
      final identity = remoteText(
        info['serverId'],
        'server identity',
        limit: 200,
      );
      final previous = _servers.where((server) => server.id == id);
      if (previous.isNotEmpty && previous.first.serverId != identity) {
        throw const RemoteLibraryException(
          'identity',
          'The server identity changed. Add a separate server only after verifying it.',
        );
      }
      final displayName = fromInvite && configId == null && info['name'] != null
          ? remoteText(info['name'], 'library name', limit: 200)
          : name;
      final response = await RemoteTransport.json(
        client,
        probe,
        ['v1', 'pair'],
        authenticated: false,
        body: {'code': code, 'deviceName': appName},
      );
      if (response['serverId'] != identity) {
        throw const RemoteLibraryException(
          'identity',
          'Pairing returned a different server identity.',
        );
      }
      final config = _validateServer(
        RemoteServerConfig(
          id: id,
          name: displayName,
          baseUrl: remoteOrigin(baseUrl, allowHttp: allowHttp).toString(),
          token: remoteText(
            response['token'],
            'server credentials',
            limit: 1024,
          ),
          serverId: identity,
          allowHttp: allowHttp,
        ),
      );
      // Pairing already checked the server identity. Save this single-use
      // result even if the first catalog fetch is interrupted.
      if (fromInvite) {
        await _storeConnection(config);
      } else {
        await saveServer(config);
      }
      return config;
    } finally {
      client.close(force: true);
    }
  });

  Future<List<RemoteBookEntry>> refresh(
    RemoteServerConfig server, {
    bool Function()? current,
  }) => _safe(() async {
    _ensureOpen();
    server = _validateServer(server);
    final client = RemoteTransport.client();
    try {
      await _identity(client, server);
      final response = await RemoteTransport.json(client, server, [
        'v1',
        'books',
      ]);
      final entries = _decodeCatalog(response['books']);
      if (current != null && !current()) return cachedBooks(server.id);
      if (response['appearance'] == 1) {
        _styleSupport.add(server.serverId);
      } else {
        _styleSupport.remove(server.serverId);
      }
      if (response['activity'] == 1) {
        _activity.add(server.serverId);
      } else {
        _activity.remove(server.serverId);
      }
      if (response['listening'] == 1) {
        _listening.add(server.serverId);
      } else {
        _listening.remove(server.serverId);
      }
      _storage.remove(server.id);
      if (response['uploads'] == 1) {
        final storage = RemoteStorage.parse(response['storage']);
        if (storage != null) _storage[server.id] = storage;
        _writable.add(server.id);
      } else {
        _writable.remove(server.id);
      }
      await _change(() async {
        if (current != null && !current()) return;
        if (!_servers.any(
          (saved) =>
              saved.id == server.id &&
              saved.serverId == server.serverId &&
              saved.token == server.token &&
              saved.baseUrl == server.baseUrl,
        )) {
          throw const RemoteLibraryException(
            'configuration',
            'Save this paired server before refreshing its catalog.',
          );
        }
        final previous = _catalogs[server.id];
        if (previous != null && jsonEncode(previous) == jsonEncode(entries)) {
          return;
        }
        final catalogs = Map<String, List<RemoteBookEntry>>.of(_catalogs)
          ..[server.id] = entries;
        await _persist(List.of(_servers), catalogs);
      });
      return List.unmodifiable(entries);
    } finally {
      client.close(force: true);
    }
  });

  Future<bool> uploadBook(
    RemoteServerConfig server,
    File file, {
    void Function(RemoteUpload transfer)? started,
  }) => _safe(() async {
    _ensureOpen();
    server = _validateServer(server);
    if (_upload != null) {
      throw const RemoteLibraryException(
        'busy',
        'An upload is already running.',
      );
    }
    if (!canUpload(server) ||
        !_servers.any(
          (s) =>
              s.id == server.id &&
              s.serverId == server.serverId &&
              s.baseUrl == server.baseUrl &&
              s.token == server.token,
        )) {
      throw const RemoteLibraryException(
        'upload',
        'Refresh a paired library with uploads enabled.',
      );
    }
    final operation = _upload = RemoteUpload(server, file, () {
      if (!_closed) notifyListeners();
    });
    try {
      started?.call(operation);
      notifyListeners();
      await _identity(operation.client, server);
      final added = await operation.send();
      await refresh(server);
      return added;
    } catch (_) {
      if (operation.cancelled) {
        throw const RemoteLibraryException(
          'upload-cancelled',
          'Upload paused. Retry the same book to resume while the server retains its partial copy.',
        );
      }
      rethrow;
    } finally {
      operation.client.close(force: true);
      _upload = null;
      if (!_closed) notifyListeners();
    }
  });

  Future<ReaderBook?> _local(String id) async {
    remoteBookId(id);
    final directory = Directory(p.join(library.root.path, id));
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    try {
      final book = await ReaderBook.load(directory.path);
      if (book.id != id) return null;
      for (final path in {
        ...book.tracks.map((track) => track.path),
        ...book.blocks
            .where((block) => block.image != null)
            .map((block) => block.image!),
      }) {
        if (await FileSystemEntity.type(
              book.resolve(path),
              followLinks: false,
            ) !=
            FileSystemEntityType.file) {
          return null;
        }
      }
      return book;
    } catch (_) {
      return null;
    }
  }

  static Future<String> manifestHash(ReaderBook book) async {
    final file = File(p.join(book.directory, 'book.json'));
    return (await crypto.sha256.bind(file.openRead()).first).toString();
  }

  static Future<void> _checkEdition(
    ReaderBook local,
    RemoteBookEntry entry,
  ) async {
    if (entry.syncManifest != null &&
        await manifestHash(local) != entry.syncManifest) {
      throw const RemoteLibraryException(
        'edition',
        'A different edition already uses this ID on this device. Give the other edition a separate book ID.',
      );
    }
  }

  Future<bool> isDownloaded(String bookId) => _safe(() async {
    _ensureOpen();
    return await _local(bookId) != null;
  });

  static Future<ReaderBook> _manifest(
    HttpClient client,
    RemoteServerConfig server,
    RemoteBookEntry entry,
    String directory, {
    File? cache,
  }) async {
    await _identity(client, server);
    client.autoUncompress = true;
    final manifest = await RemoteTransport.json(client, server, [
      'v1',
      'books',
      entry.id,
      entry.revision,
      'manifest',
    ], maximumBytes: 64 * 1024 * 1024);
    final book = _validateManifest(manifest, entry, directory);
    if (cache != null) {
      try {
        await cache.parent.create(recursive: true);
        final tmp = File('${cache.path}.${remoteNonce()}.tmp');
        try {
          await tmp.writeAsString(jsonEncode(manifest));
          if (await tmp.length() <= 64 * 1024 * 1024) {
            await tmp.rename(cache.path);
          }
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
      } on FileSystemException {
        /* Cache is optional. */
      }
    }
    return book;
  }

  static ReaderBook _validateManifest(
    Map<String, dynamic> manifest,
    RemoteBookEntry entry,
    String directory,
  ) {
    return _checkBook(ReaderBook.fromJson(manifest, directory), entry);
  }

  static ReaderBook _checkBook(ReaderBook book, RemoteBookEntry entry) {
    if (book.id != entry.id ||
        book.format != entry.format ||
        book.title != entry.title ||
        book.author != entry.author) {
      throw const RemoteLibraryException(
        'protocol',
        'The book manifest does not match its catalog. Refresh the catalog.',
      );
    }
    final images = book.blocks
        .where((block) => block.image != null)
        .map((block) => block.image!);
    if (entry.coverPath != null && !images.contains(entry.coverPath)) {
      throw const RemoteLibraryException(
        'protocol',
        'The catalog cover is not referenced by the book.',
      );
    }
    return book;
  }

  /// Discovery never commandeers the reader's media bridge. The cache is
  /// scoped to this pairing and immutable revision, never a title or book ID alone.
  Future<ReaderBook> indexBook(
    RemoteServerConfig server,
    RemoteBookEntry entry, {
    bool forPlayback = false,
  }) async {
    _ensureOpen();
    server = _validateServer(server);
    entry = RemoteBookEntry.fromJson(entry.toJson());
    final key = _ebookKey(server, entry);
    final pinned = _pins.containsKey(key);
    final root = pinned ? _pinPath(key) : p.join(_directory.path, 'index');
    final name = pinned ? 'edition' : key;
    final taskKey = '$root/$name/${entry.indexHash}/$forPlayback';
    final job = _loading.putIfAbsent(
      taskKey,
      () =>
          compute(_loadIndex, (server, entry, root, name, forPlayback, pinned)),
    );
    try {
      final book = await job;
      _ensureOpen();
      playbackSource[book] = (server: server, entry: entry);
      return book;
    } finally {
      if (identical(_loading[taskKey], job)) _loading.remove(taskKey);
    }
  }

  static Future<ReaderBook> _loadIndex(
    (RemoteServerConfig, RemoteBookEntry, String, String, bool, bool) request,
  ) async {
    final (server, entry, root, name, forPlayback, pinned) = request;
    final directory = pinned
        ? p.join(root, 'assets')
        : p.join(p.dirname(root), 'metadata', server.id, entry.id);
    final compact = File(p.join(root, '$name.idx'));
    final legacy = File(p.join(root, '$name.json'));
    ReaderBook? cached;
    if (await compact.exists()) {
      try {
        final hash = pinned
            ? await File(p.join(root, 'digest')).readAsString()
            : entry.indexHash;
        if (hash != null && await compact.length() <= ReadingIndex.maxBytes) {
          cached = await _decodeIndex(
            await compact.readAsBytes(),
            hash,
            entry,
            directory,
          );
          if (!pinned) await compact.setLastModified(DateTime.now());
        }
      } catch (_) {
        /* Try the legacy cache or refill a damaged temporary index. */
      }
    }
    if (cached == null &&
        await legacy.exists() &&
        await legacy.length() <= ReadingIndex.maxBytes) {
      try {
        cached = _validateManifest(
          jsonDecode(await legacy.readAsString()),
          entry,
          directory,
        );
        if (!pinned) await legacy.setLastModified(DateTime.now());
      } catch (_) {
        /* Recover on next connection. */
      }
    }
    if (cached != null && !forPlayback) return cached;
    if (cached == null && pinned) {
      throw const RemoteLibraryException(
        'storage',
        'Cannot read this ebook. Remove its offline text and download it again.',
      );
    }
    final client = RemoteTransport.client();
    try {
      if (cached != null) {
        await _identity(client, server);
        final response = await RemoteTransport.request(client, server, [
          'v1',
          'books',
          entry.id,
          entry.revision,
          'manifest',
        ], method: 'HEAD');
        if (response.statusCode == 200) return cached;
        if (response.statusCode != 405 && response.statusCode != 501) {
          throw remoteHttpFailure(response.statusCode);
        }
        return await _manifest(client, server, entry, directory);
      }
      ReaderBook result;
      if (entry.indexHash != null) {
        await _identity(client, server);
        final response = await RemoteTransport.request(client, server, [
          'v1',
          'books',
          entry.id,
          entry.revision,
          'reading-index',
        ]);
        if (response.statusCode != 200) {
          throw remoteHttpFailure(response.statusCode);
        }
        if (response.contentLength != entry.indexBytes) {
          throw const RemoteLibraryException(
            'protocol',
            'Reading index size changed. Refresh your library.',
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(
          const Duration(seconds: 30),
        )) {
          if (bytes.length + chunk.length > entry.indexBytes) {
            throw const FormatException('Oversized index');
          }
          bytes.add(chunk);
        }
        final data = bytes.takeBytes();
        if (data.length != entry.indexBytes) {
          throw const FormatException('Incomplete index');
        }
        result = await _decodeIndex(data, entry.indexHash!, entry, directory);
        try {
          await compact.parent.create(recursive: true);
          final tmp = File('${compact.path}.${remoteNonce()}.tmp');
          try {
            await tmp.writeAsBytes(data);
            await tmp.rename(compact.path);
          } finally {
            if (await tmp.exists()) await tmp.delete();
          }
        } on FileSystemException {
          /* Caching is optional. */
        }
      } else {
        result = await _manifest(
          client,
          server,
          entry,
          directory,
          cache: legacy,
        );
      }
      await _trimIndex(Directory(root));
      return result;
    } finally {
      client.close(force: true);
    }
  }

  static Future<ReaderBook> _decodeIndex(
    Uint8List data,
    String hash,
    RemoteBookEntry entry,
    String directory,
  ) async {
    if (crypto.sha256.convert(data).toString() != hash) {
      throw const RemoteLibraryException(
        'protocol',
        'Reading index checksum mismatch. Refresh your library.',
      );
    }
    return _checkBook(await ReadingIndex.decode(data, directory), entry);
  }

  static Future<void> _trimIndex(Directory root, {String? forget}) async {
    try {
      if (!await root.exists()) return;
      final files = <(File, FileStat)>[];
      await for (final f in root.list(followLinks: false)) {
        if (f is File &&
            RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}\.(json|idx)$')
                .hasMatch(p.basename(f.path))) {
          files.add((f, await f.stat()));
        }
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var bytes = 0;
      for (final (file, stat) in files) {
        if (forget != null
            ? p.basename(file.path).startsWith(forget)
            : (bytes += stat.size) > 128 * 1024 * 1024) {
          await file.delete();
        }
      }
    } on FileSystemException {
      /* Retry on the next index fill. */
    }
  }

  Future<ReaderBook> openBook(
    RemoteServerConfig server,
    RemoteBookEntry entry,
  ) => _safe(() async {
    _ensureOpen();
    final generation = ++_playbackGeneration;
    entry = RemoteBookEntry.fromJson(entry.toJson());
    final local = await _local(entry.id);
    _ensureOpen();
    if (local != null) {
      await _checkEdition(local, entry);
      playbackSource[local] = (server: server, entry: entry);
      return local;
    }
    server = _validateServer(server);
    final pinned = hasEbook(server, entry);
    final book = await indexBook(server, entry, forPlayback: !pinned);
    _ensureOpen();
    if (generation != _playbackGeneration) {
      throw const RemoteLibraryException(
        'cancelled',
        'This playback request was replaced.',
      );
    }
    for (final previous in _bridges.values.toList()) {
      await previous.close();
    }
    _bridges.clear();
    if (!book.format.audio &&
        (pinned || !book.blocks.any((b) => b.image != null))) {
      return book;
    }
    final bridge = await RemoteMediaBridge.open(
      server,
      entry,
      book,
      verifySource: pinned ? (client) => _identity(client, server) : null,
    );
    if (_closed || generation != _playbackGeneration) {
      await bridge.close();
      throw const RemoteLibraryException(
        'cancelled',
        'This playback request was closed or replaced.',
      );
    }
    final remote = ReaderBook(
      id: book.id,
      title: book.title,
      author: book.author,
      directory: book.directory,
      blocks: book.blocks,
      tracks: book.tracks,
      cues: book.cues,
      alignment: book.alignment,
      mediaUris: pinned && hasEbook(server, entry)
          ? {
              for (final track in book.tracks)
                track.path: bridge.mediaUris[track.path]!,
            }
          : bridge.mediaUris,
      mediaErrors: bridge.errors,
    );
    _bridges[remote] = bridge;
    playbackSource[remote] = (server: server, entry: entry);
    return remote;
  });

  Future<void> releasePlayback(ReaderBook book) async {
    await _bridges.remove(book)?.close();
  }

  Future<ReaderBook> downloadBook(
    RemoteServerConfig server,
    RemoteBookEntry entry,
  ) => _safe(() async {
    _ensureOpen();
    entry = RemoteBookEntry.fromJson(entry.toJson());
    final local = await _local(entry.id);
    if (local != null) {
      await _checkEdition(local, entry);
      playbackSource[local] = (server: server, entry: entry);
      return local;
    }
    _ensureOpen();
    server = _validateServer(server);
    final key = p.normalize(library.root.absolute.path);
    if (_downloadFuture != null || !_activeDownloadRoots.add(key)) {
      throw const RemoteLibraryException(
        'busy',
        'Another book download is already active.',
      );
    }
    _cancelled = false;
    final future = _downloadBook(server, entry);
    _downloadFuture = future;
    try {
      return await future;
    } finally {
      _activeDownloadRoots.remove(key);
      _downloadFuture = null;
      _downloadClient?.close(force: true);
      _downloadClient = null;
      _download = null;
      if (!_closed) notifyListeners();
    }
  });

  void _downloadState(RemoteBookEntry entry, int received, String phase) {
    _download = RemoteDownloadStatus(
      bookId: entry.id,
      receivedBytes: received,
      totalBytes: entry.packageBytes,
      phase: phase,
      cancelling: _cancelled,
    );
    if (!_closed) notifyListeners();
  }

  void _checkCancelled() {
    if (_cancelled || _closed) {
      throw const RemoteLibraryException(
        'cancelled',
        'Book download cancelled.',
      );
    }
  }

  File _partial(RemoteServerConfig server, RemoteBookEntry entry) {
    final hash = crypto.sha256.convert(
      utf8.encode(
        jsonEncode([
          server.serverId,
          entry.id,
          entry.revision,
          entry.packageBytes,
        ]),
      ),
    );
    return File(p.join(_directory.path, 'partials', '$hash.part'));
  }

  Future<void> _trimPartials() async {
    final folder = Directory(p.join(_directory.path, 'partials'));
    if (!await folder.exists()) return;
    final deadline = DateTime.now().subtract(const Duration(days: 7));
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^[a-f0-9]{64}\.part$').hasMatch(p.basename(entity.path)) &&
          (await entity.lastModified()).isBefore(deadline)) {
        await entity.delete();
      }
    }
  }

  Future<ReaderBook> _downloadBook(
    RemoteServerConfig server,
    RemoteBookEntry entry,
  ) async {
    final partial = _partial(server, entry);
    var resumable = false;
    var preserve = true;
    final client = RemoteTransport.client();
    _downloadClient = client;
    var received = 0;
    try {
      _downloadState(entry, 0, 'checking');
      if (await Directory(p.join(library.root.path, entry.id)).exists()) {
        throw const RemoteLibraryException(
          'storage',
          'An incomplete local copy already exists. Remove that copy before downloading again.',
        );
      }
      if (!await DownloadInfo.fits(library.root, entry.expandedBytes)) {
        throw const RemoteLibraryException(
          'storage',
          'This book exceeds your device limit. Open Offline library → Storage to change it.',
        );
      }
      await _identity(client, server);
      _checkCancelled();
      await partial.parent.create(recursive: true);
      final type = await FileSystemEntity.type(
        partial.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.file) {
        received = await partial.length();
        if (received >= entry.packageBytes ||
            (await partial.lastModified()).isBefore(
              DateTime.now().subtract(const Duration(days: 7)),
            )) {
          await partial.delete();
          received = 0;
        }
      } else if (type != FileSystemEntityType.notFound) {
        throw const RemoteLibraryException(
          'storage',
          'Cannot open temporary download.',
        );
      }
      if (await library.freeBytes() <
          entry.packageBytes -
              received +
              entry.expandedBytes +
              importReserveBytes) {
        throw const RemoteLibraryException(
          'storage',
          'Not enough free space for the remaining download, expanded book and 64 MiB reserve.',
        );
      }
      _checkCancelled();
      final response = await RemoteTransport.request(
        client,
        server,
        ['v1', 'books', entry.id, entry.revision, 'package'],
        headers: received == 0
            ? const {}
            : {
                HttpHeaders.rangeHeader: 'bytes=$received-',
                HttpHeaders.ifRangeHeader: '"${entry.revision}"',
              },
      );
      if (response.statusCode == HttpStatus.ok) {
        // A server ignoring Range sent a full replacement. Never append it.
        if (received != 0 &&
            await library.freeBytes() <
                entry.packageBytes + entry.expandedBytes + importReserveBytes) {
          throw const RemoteLibraryException(
            'storage',
            'Not enough free space to restart this download.',
          );
        }
        received = 0;
      } else if (response.statusCode == HttpStatus.partialContent) {
        if (received == 0 ||
            response.headers.value(HttpHeaders.contentRangeHeader) !=
                'bytes $received-${entry.packageBytes - 1}/${entry.packageBytes}') {
          throw const RemoteLibraryException(
            'integrity',
            'Incorrect resume range. Retry to download a fresh copy.',
          );
        }
      } else {
        throw remoteHttpFailure(response.statusCode);
      }
      if (response.contentLength != entry.packageBytes - received ||
          response.headers.value(HttpHeaders.etagHeader) !=
              '"${entry.revision}"') {
        throw const RemoteLibraryException(
          'integrity',
          'The package length or revision does not match the catalog. Refresh and try again.',
        );
      }
      resumable =
          response.statusCode == HttpStatus.partialContent ||
          response.headers
                  .value(HttpHeaders.acceptRangesHeader)
                  ?.toLowerCase() ==
              'bytes';
      preserve = false;
      _downloadState(entry, received, 'downloading');
      var lastUpdate = DateTime.now();
      final sink = partial.openWrite(
        mode: received == 0 ? FileMode.write : FileMode.append,
      );
      // addStream applies filesystem backpressure and propagates disk failures.
      Stream<List<int>> checked() async* {
        await for (final chunk
            in response.timeout(const Duration(seconds: 30)).handleError((
              Object _,
            ) {
              // Socket reads can report FileSystemException on Windows too.
              throw const RemoteLibraryException(
                'network',
                'The package transfer was interrupted. No partial copy was installed.',
              );
            })) {
          _checkCancelled();
          received += chunk.length;
          if (received > entry.packageBytes) {
            throw const RemoteLibraryException(
              'integrity',
              'The package exceeds its advertised length.',
            );
          }
          if (DateTime.now().difference(lastUpdate).inMilliseconds >= 100) {
            _downloadState(entry, received, 'downloading');
            lastUpdate = DateTime.now();
          }
          yield chunk;
        }
      }

      try {
        await sink.addStream(checked());
        await sink.flush();
      } catch (error, stack) {
        try {
          await sink.close();
        } catch (_) {
          // Preserve the original transfer/write failure over close cleanup.
        }
        Error.throwWithStackTrace(error, stack);
      }
      await sink.close();
      _checkCancelled();
      if (received != entry.packageBytes ||
          await partial.length() != entry.packageBytes) {
        throw const RemoteLibraryException(
          'integrity',
          'The downloaded package is incomplete.',
        );
      }
      _downloadState(entry, received, 'verifying');
      final digest = await crypto.sha256
          .bind(
            partial.openRead().map((chunk) {
              _checkCancelled();
              return chunk;
            }),
          )
          .first;
      _checkCancelled();
      if (digest.toString() != entry.sha256) {
        throw const RemoteLibraryException(
          'integrity',
          'The downloaded package checksum does not match.',
        );
      }
      _downloadState(entry, received, 'importing');
      // This performs a fresh native free-space query after validated ZIP
      // metadata, and cancellation checks before every entry and final commit.
      final book = await library.importPackage(
        partial.path,
        expectedBookId: entry.id,
        downloadKey: DownloadInfo.key(
          server.serverId,
          entry.id,
          entry.revision,
        ),
        maximumExpandedBytes: entry.expandedBytes,
        isCancelled: () => _cancelled || _closed,
      );
      return book;
    } catch (error) {
      _checkCancelled();
      if (error is RemoteLibraryException) {
        if (error.code == 'integrity') preserve = false;
        if (error.code == 'network' &&
            resumable &&
            received > 0 &&
            received < entry.packageBytes) {
          preserve = true;
          throw const RemoteLibraryException(
            'network',
            'Download interrupted. Choose Download again to resume.',
          );
        }
        rethrow;
      }
      if (error is FormatException) {
        throw const RemoteLibraryException(
          'integrity',
          'The downloaded package failed safe book validation.',
        );
      }
      if (error is FileSystemException) {
        throw const RemoteLibraryException(
          'storage',
          'Cannot save or extract this book. Check current free space and permissions.',
        );
      }
      throw const RemoteLibraryException(
        'network',
        'The package transfer was interrupted. No partial copy was installed.',
      );
    } finally {
      client.close(force: true);
      if ((!preserve || _cancelled) &&
          await FileSystemEntity.type(partial.path, followLinks: false) ==
              FileSystemEntityType.file) {
        await partial.delete();
      }
    }
  }

  void cancelDownload() {
    if (_downloadFuture == null || _cancelled) return;
    _cancelled = true;
    _downloadClient?.close(force: true);
    final current = _download;
    if (current != null) {
      _download = RemoteDownloadStatus(
        bookId: current.bookId,
        receivedBytes: current.receivedBytes,
        totalBytes: current.totalBytes,
        phase: current.phase,
        cancelling: true,
      );
      if (!_closed) notifyListeners();
    }
  }

  Future<void> removeDownload(String bookId) => _safe(() async {
    _ensureOpen();
    remoteBookId(bookId);
    if (_download?.bookId == bookId) {
      throw const RemoteLibraryException(
        'busy',
        'Cancel the active download before removing its local copy.',
      );
    }
    await library.removeBook(bookId);
    if (!_closed) notifyListeners();
  });

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _upload?.cancel();
    _playbackGeneration++;
    cancelDownload();
    await _covers?.close();
    try {
      await _downloadFuture;
    } catch (_) {}
    await _changing;
    for (final bridge in _bridges.values.toList()) {
      await bridge.close();
    }
    _bridges.clear();
    super.dispose();
  }
}

/// Optional, in-memory report from the last successful catalog refresh.
class RemoteStorage {
  final int cacheBytes;
  final int? freeBytes;
  final int? reserveBytes;
  const RemoteStorage._(this.cacheBytes, this.freeBytes, this.reserveBytes);

  static RemoteStorage? parse(Object? value) {
    if (value case {'cacheBytes': int cache} when cache >= 0) {
      if (value case {'freeBytes': int free, 'reserveBytes': int reserve}
          when free >= 0 && reserve >= 0) {
        return RemoteStorage._(cache, free, reserve);
      }
      return RemoteStorage._(cache, null, null);
    }
    return null;
  }
}
