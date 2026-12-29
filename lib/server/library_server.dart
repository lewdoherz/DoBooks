import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../annotations.dart';
import '../book_details.dart';
import '../reading_plan.dart';
import '../book.dart';
import '../branding.dart';
import '../listening_data.dart';
import 'listening_store.dart';
import '../reading_style.dart';
import 'style_store.dart';
import 'auth.dart';
import 'library_index.dart';
import 'uploads.dart';

export 'auth.dart' show PairingCode;
export 'library_index.dart' show ServerIndexLimits;

class LibraryServerOptions {
  final Directory libraryDirectory, configurationDirectory;
  final String bindAddress, name;
  final int port;
  final bool allowLanHttp, revokeClientsOnStart, syncProgress, allowUploads;
  final String? certificatePath, privateKeyPath;
  final ServerIndexLimits limits;
  const LibraryServerOptions({
    required this.libraryDirectory,
    required this.configurationDirectory,
    this.bindAddress = '127.0.0.1',
    this.port = 8765,
    this.name = defaultLibraryName,
    this.allowLanHttp = false,
    this.revokeClientsOnStart = false,
    this.syncProgress = false,
    this.allowUploads = false,
    this.certificatePath,
    this.privateKeyPath,
    this.limits = const ServerIndexLimits(),
  });
}

class ByteRange {
  final int start, end;
  const ByteRange(this.start, this.end);
  int get length => end - start + 1;

  /// Throws FormatException for malformed, multiple or unsatisfiable ranges.
  static ByteRange parse(String value, int length) {
    final match = RegExp(r'^bytes=([0-9]*)-([0-9]*)$').firstMatch(value);
    if (match == null || length <= 0) {
      throw const FormatException('Invalid range.');
    }
    final first = match.group(1)!;
    final last = match.group(2)!;
    if (first.isEmpty) {
      if (last.isEmpty) throw const FormatException('Invalid range.');
      final suffix = _number(last, length);
      if (suffix == 0) throw const FormatException('Invalid range.');
      return ByteRange(suffix >= length ? 0 : length - suffix, length - 1);
    }
    final start = _number(first, length);
    final end = last.isEmpty ? length - 1 : _number(last, length - 1);
    if (start >= length || end < start) {
      throw const FormatException('Invalid range.');
    }
    return ByteRange(start, end >= length ? length - 1 : end);
  }

  // Saturate arbitrary-length decimal HTTP numerals without integer overflow.
  static int _number(String value, int ceiling) {
    var first = 0;
    while (first < value.length - 1 && value.codeUnitAt(first) == 48) {
      first++;
    }
    final digits = first == 0 ? value : value.substring(first);
    final maximum = ceiling.toString();
    if (digits.length > maximum.length ||
        (digits.length == maximum.length && digits.compareTo(maximum) > 0)) {
      return ceiling;
    }
    return int.parse(digits);
  }
}

/// Pure Dart owner-controlled server. No autostart, writes to source, arbitrary
/// filesystem routes, firewall changes, credentials in URLs, or diagnostic logs.
class LibraryServer {
  final LibraryServerOptions options;
  final ServerAuth _auth;
  final LibraryIndex _index;
  final HttpServer _http;
  Uploads? _uploads;
  final Set<Future<void>> _requests = {};
  final Set<HttpResponse> _responses = {};
  bool _stopping = false;
  int _active = 0;
  int _authEpoch = 0;
  Future<void> _progressWrites = Future.value();
  final _detailVersions = <String, int>{};
  File _detailsFile(String revision) =>
      File(p.join(privateDirectory.path, 'details-$revision.json'));
  Future<EditionDetails> _details(String revision) async {
    final file = _detailsFile(revision);
    if (!await file.exists()) return const EditionDetails.empty();
    if (await file.length() > BookDetails.maxBytes) {
      throw const FileSystemException('Invalid details');
    }
    return EditionDetails.parse(jsonDecode(await file.readAsString()));
  }

  Future<int?> _detailVersion(String revision) async {
    final cached = _detailVersions[revision];
    if (cached != null) return cached;
    try {
      final current = await _details(revision);
      return _detailVersions[revision] ??= current.version;
    } catch (_) {
      // A damaged sidecar must not hide the rest of the catalog.
      return null;
    }
  }

  final _planVersions = <String, int>{};
  File _planFile(String revision) =>
      File(p.join(privateDirectory.path, 'plan-$revision.json'));
  Future<VersionedPlan> _plan(String revision) async {
    final file = _planFile(revision);
    if (!await file.exists()) return const VersionedPlan.empty();
    if (await file.length() > 32768) {
      throw const FileSystemException('Invalid reading plan');
    }
    return VersionedPlan.parse(jsonDecode(await file.readAsString()));
  }

  Future<int?> _planVersion(String revision) async {
    final cached = _planVersions[revision];
    if (cached != null) return cached;
    try {
      final current = await _plan(revision);
      return _planVersions[revision] ??= current.version;
    } catch (_) {
      // A damaged sidecar must not hide the rest of the catalog.
      return null;
    }
  }

  Future<void>? _stopped;
  LibraryServer._(this.options, this._auth, this._index, this._http);

  String get serverId => _auth.serverId;
  int get port => _http.port;
  String get boundAddress => _http.address.address;
  bool get usesTls => options.certificatePath != null;
  bool get isRunning => !_stopping;
  int get clientCount => _auth.clientCount;
  PairingCode? get activePairingCode => _auth.activePairingCode;
  Directory get privateDirectory => _auth.privateDirectory;
  List<String> get warnings => _index.warnings;

  static Future<LibraryServer> start(LibraryServerOptions options) async {
    if (options.port < 0 ||
        options.port > 65535 ||
        options.name.trim().isEmpty ||
        options.name.length > 80 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(options.name)) {
      throw const FormatException('Invalid server name or port.');
    }
    final address = InternetAddress.tryParse(options.bindAddress);
    if (address == null || address.isMulticast) {
      throw const FormatException(
        'Bind address must be an explicit local IP address.',
      );
    }
    final tls =
        options.certificatePath != null || options.privateKeyPath != null;
    if (tls &&
        (options.certificatePath == null || options.privateKeyPath == null)) {
      throw const FormatException(
        'TLS requires both certificate and private key.',
      );
    }
    if (!tls && !address.isLoopback && !options.allowLanHttp) {
      throw const FormatException(
        'LAN HTTP requires explicit trusted-LAN consent.',
      );
    }
    final source = Directory(
      await options.libraryDirectory.resolveSymbolicLinks(),
    );
    await options.configurationDirectory.create(recursive: true);
    final configuration = Directory(
      await options.configurationDirectory.resolveSymbolicLinks(),
    );
    if (p.equals(source.path, configuration.path) ||
        p.isWithin(source.path, configuration.path) ||
        p.isWithin(configuration.path, source.path)) {
      throw const FormatException(
        'Library and private configuration must be separate directories.',
      );
    }
    final auth = await ServerAuth.open(configuration);
    Directory? cache;
    LibraryIndex? index;
    HttpServer? http;
    try {
      if (options.revokeClientsOnStart) await auth.revokeAll();
      // The exclusive owner lock makes abandoned runs safe to reclaim. Only
      // this implementation's reserved cache namespace inside private config
      // is touched, never a user-selected source or unrelated config file.
      await for (final entity in auth.privateDirectory.list(
        followLinks: false,
      )) {
        if (entity is Directory &&
            RegExp(r'^cache-[A-Za-z0-9]+$').hasMatch(p.basename(entity.path))) {
          await entity.delete(recursive: true);
        }
      }
      cache = await auth.privateDirectory.createTemp('cache-');
      final uploads = await Uploads.prepare(
        auth.privateDirectory,
        options.allowUploads,
      );
      index = LibraryIndex(
        source,
        cache,
        limits: options.limits,
        uploads: uploads,
      );
      await index.refresh();
      if (tls) {
        final context = SecurityContext()
          ..useCertificateChain(options.certificatePath!)
          ..usePrivateKey(options.privateKeyPath!);
        http = await HttpServer.bindSecure(
          address,
          options.port,
          context,
          shared: false,
        );
      } else {
        http = await HttpServer.bind(address, options.port, shared: false);
      }
      http.autoCompress = false;
      http.idleTimeout = const Duration(seconds: 15);
      final server = LibraryServer._(options, auth, index, http);
      if (options.allowUploads) {
        final transfers = Uploads(index, uploads!);
        await transfers.restore();
        server._uploads = transfers;
      }
      http.listen(server._accept, onError: (Object _) {});
      return server;
    } catch (_) {
      await http?.close(force: true);
      if (index != null) {
        await index.close();
      } else if (cache != null && await cache.exists()) {
        await cache.delete(recursive: true);
      }
      await auth.close();
      rethrow;
    }
  }

  PairingCode generatePairingCode() => _auth.generatePairingCode();
  Future<File> writePairingFile(String filename, PairingCode code) =>
      _auth.writePairingFile(filename, code);
  Future<void> revokeAllClients() async {
    await _auth.revokeAll();
    _authEpoch++;
    // Revocation also cuts off already-authenticated media transfers.
    for (final response in _responses.toList()) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> refresh() => _index.refresh();

  void _accept(HttpRequest request) {
    if (_stopping || _active >= 64) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      request.response.contentLength = 0;
      unawaited(request.response.close());
      return;
    }
    _active++;
    _responses.add(request.response);
    late Future<void> operation;
    operation = _handle(request).whenComplete(() {
      _active--;
      _responses.remove(request.response);
      _requests.remove(operation);
    });
    _requests.add(operation);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    StreamIterator<List<int>>? bodyReader;
    var bodyComplete = false;
    response.headers.set(HttpHeaders.cacheControlHeader, 'private, no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    try {
      final parts = request.uri.pathSegments;
      if (request.uri.hasQuery ||
          parts.any((s) => s.isEmpty || s.contains('/') || s.contains('\\'))) {
        await _error(response, 400, 'Invalid request path.');
        return;
      }
      if (parts.length == 2 && parts[0] == 'v1' && parts[1] == 'info') {
        if (request.method != 'GET') {
          await _method(response, 'GET');
          return;
        }
        await _json(response, {
          'protocol': 1,
          'serverId': serverId,
          'name': options.name,
        });
        return;
      }
      if (parts.length == 2 && parts[0] == 'v1' && parts[1] == 'pair') {
        if (request.method != 'POST') {
          await _method(response, 'POST');
          return;
        }
        if (request.headers.contentLength > 4096) {
          throw const _BodyTooLarge();
        }
        bodyReader = StreamIterator<List<int>>(request);
        final body = await _smallBody(bodyReader);
        bodyComplete = true;
        final decoded = jsonDecode(utf8.decode(body));
        if (decoded is! Map<String, dynamic> ||
            decoded['code'] is! String ||
            !RegExp(r'^[0-9]{6}$').hasMatch(decoded['code'] as String) ||
            decoded['deviceName'] is! String ||
            (decoded['deviceName'] as String).trim().isEmpty ||
            (decoded['deviceName'] as String).length > 80) {
          await _error(response, 400, 'Invalid pairing request.');
          return;
        }
        final token = await _auth.pair(
          decoded['code'] as String,
          decoded['deviceName'] as String,
        );
        if (token == null) {
          await _error(
            response,
            403,
            'Pairing code is unavailable or incorrect.',
          );
          return;
        }
        await _json(response, {'token': token, 'serverId': serverId});
        return;
      }
      if (!_auth.accepts(_header(request, HttpHeaders.authorizationHeader))) {
        response.headers.set(HttpHeaders.wwwAuthenticateHeader, 'Bearer');
        await _error(response, 401, 'Authentication required.');
        return;
      }
      if (options.syncProgress &&
          parts.length == 2 &&
          parts[0] == 'v1' &&
          (parts[1] == 'listening' || parts[1] == 'appearance')) {
        final appearance = parts[1] == 'appearance';
        final limit = appearance ? styleLimit : listeningRequestLimit;
        if (request.method != 'POST') {
          await _method(response, 'POST');
          return;
        }
        if (request.contentLength > limit) {
          throw const _BodyTooLarge();
        }
        bodyReader = StreamIterator<List<int>>(request);
        final raw = await _smallBody(bodyReader, limit: limit);
        bodyComplete = true;
        final update = jsonDecode(utf8.decode(raw));
        final epoch = _authEpoch;
        bool authorized() =>
            !_stopping &&
            epoch == _authEpoch &&
            _auth.accepts(_header(request, HttpHeaders.authorizationHeader));
        final task = _progressWrites.then(
          (_) => appearance
              ? exchangeStyles(
                  File(p.join(privateDirectory.path, 'appearance-v1.json')),
                  update,
                  authorized,
                )
              : exchangeListening(
                  File(p.join(privateDirectory.path, 'listening-v1.json')),
                  _index,
                  update,
                  authorized,
                ),
        );
        _progressWrites = task.then<void>((_) {}, onError: (Object _) {});
        final result = await task;
        if (result == null) {
          await _error(response, 409, 'Refresh the catalog.');
        } else {
          await _json(response, result);
        }
        return;
      }
      if (_uploads != null &&
          parts.length == 3 &&
          parts[0] == 'v1' &&
          parts[1] == 'uploads') {
        final epoch = _authEpoch;
        final result = await _uploads!.handle(
          request,
          parts[2],
          () => !_stopping && epoch == _authEpoch,
        );
        await _json(response, result);
        return;
      }
      if (parts.length < 2 || parts[0] != 'v1' || parts[1] != 'books') {
        await _error(response, 404, 'Unknown resource.');
        return;
      }
      if (parts.length == 2) {
        if (request.method != 'GET') {
          await _method(response, 'GET');
          return;
        }
        await _index.refresh();
        await _json(response, {
          'books': [
            for (final book in _index.books)
              if ((book.durations.isNotEmpty && book.blockLengths.isNotEmpty) ||
                  request.headers.value('X-DoBooks-Standalone') == '1')
                {
                  ...book.toJson(),
                  if (options.syncProgress) 'syncManifest': book.manifestDigest,
                  if (options.syncProgress && book.blockLengths.isNotEmpty)
                    'textPlaces': 1,
                  if (options.syncProgress) 'passages': 1,
                  if (options.syncProgress)
                    'detailsVersion': await _detailVersion(book.revision),
                  if (options.syncProgress) 'editionLinks': 1,
                  if (options.syncProgress)
                    'planVersion': await _planVersion(book.revision),
                },
          ],
          'warnings': _index.warnings,
          if (_uploads != null) ...{
            'uploads': 1,
            'storage': await _index.storage(),
          },
          if (options.syncProgress) 'listening': 1,
          if (options.syncProgress) 'activity': 1,
          if (options.syncProgress) 'appearance': 1,
        });
        return;
      }
      if (!RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(parts[2])) {
        await _error(response, 400, 'Invalid book ID.');
        return;
      }
      if (parts.length < 5 || !RegExp(r'^[a-f0-9]{64}$').hasMatch(parts[3])) {
        await _error(response, 409, 'A current content revision is required.');
        return;
      }
      // Refresh stats, not archive decoding/hashing, for unchanged sources.
      await _index.refresh();
      final book = _index.book(parts[2]);
      if (book == null) {
        await _error(
          response,
          _index.knownId(parts[2]) ? 409 : 404,
          'Book is unavailable.',
        );
        return;
      }
      if (book.revision != parts[3] || !await _index.isCurrent(book)) {
        await _error(
          response,
          409,
          'Book source changed; refresh the catalog.',
        );
        return;
      }
      if (options.syncProgress && parts.length == 5 && parts[4] == 'details') {
        EditionDetails? update;
        var supportsLinks = false;
        if (request.method == 'POST') {
          if (request.contentLength > BookDetails.maxBytes) {
            throw const _BodyTooLarge();
          }
          bodyReader = StreamIterator<List<int>>(request);
          final raw = await _smallBody(bodyReader, limit: BookDetails.maxBytes);
          bodyComplete = true;
          final data = jsonDecode(utf8.decode(raw));
          update = EditionDetails.parse(data);
          supportsLinks = data['editionLinks'] == 1;
        } else if (request.method != 'GET') {
          await _method(response, 'GET, POST');
          return;
        }
        final op = _progressWrites.then((_) async {
          final existing = await _details(book.revision);
          if (!await _index.isCurrent(book) ||
              !_auth.accepts(
                _header(request, HttpHeaders.authorizationHeader),
              )) {
            return null;
          }
          final change = update;
          if (change == null) return existing.toJson();
          // Legacy clients edit the fields they understand without unlinking.
          final value = supportsLinks
              ? change.value
              : change.value.linked(existing.value.editionGroup);
          if (value.same(existing.value)) {
            return {...existing.toJson(), 'accepted': true};
          }
          if (change.version != existing.version) {
            return {...existing.toJson(), 'accepted': false};
          }
          final next = EditionDetails(existing.version + 1, value);
          final encoded = jsonEncode(next);
          if (utf8.encode(encoded).length > BookDetails.maxBytes) {
            throw const _BodyTooLarge();
          }
          await privateAtomicWrite(_detailsFile(book.revision), encoded);
          _detailVersions[book.revision] = next.version;
          return {...next.toJson(), 'accepted': true};
        });
        _progressWrites = op.then<void>((_) {}, onError: (Object _) {});
        final data = await op;
        if (data == null) {
          await _error(response, 409, 'Registration or book changed.');
        } else {
          await _json(response, data);
        }
        return;
      }
      if (options.syncProgress && parts.length == 5 && parts[4] == 'plan') {
        VersionedPlan? update;
        if (request.method == 'POST') {
          if (request.contentLength > 32768) {
            throw const _BodyTooLarge();
          }
          bodyReader = StreamIterator<List<int>>(request);
          final raw = await _smallBody(bodyReader, limit: 32768);
          bodyComplete = true;
          update = VersionedPlan.parse(jsonDecode(utf8.decode(raw)));
          final pos = update.value.textPlace;
          if (pos != null &&
              (pos.block >= book.blockLengths.length ||
                  pos.chapter > pos.block ||
                  pos.offset > book.blockLengths[pos.block])) {
            throw const FormatException('Reading place outside book.');
          }
        } else if (request.method != 'GET') {
          await _method(response, 'GET, POST');
          return;
        }
        final op = _progressWrites.then((_) async {
          final existing = await _plan(book.revision);
          if (!await _index.isCurrent(book) ||
              !_auth.accepts(
                _header(request, HttpHeaders.authorizationHeader),
              )) {
            return null;
          }
          final change = update;
          if (change == null) return existing.toJson();
          // Pre-0.21 clients omit the ebook place on ratings and queue edits.
          final value = change.value.textPlace == null
              ? change.value.atText(existing.value.textPlace)
              : change.value;
          if (value.same(existing.value)) {
            return {...existing.toJson(), 'accepted': true};
          }
          if (change.version != existing.version) {
            return {...existing.toJson(), 'accepted': false};
          }
          final moved = value.textPlace != existing.value.textPlace;
          final next = VersionedPlan(
            existing.version + 1,
            value,
            textDevice: moved ? change.textDevice : existing.textDevice,
            textSavedAt: moved
                ? DateTime.now().millisecondsSinceEpoch
                : existing.textSavedAt,
          );
          final encoded = jsonEncode(next);
          if (utf8.encode(encoded).length > 32768) {
            throw const _BodyTooLarge();
          }
          await privateAtomicWrite(_planFile(book.revision), encoded);
          _planVersions[book.revision] = next.version;
          return {...next.toJson(), 'accepted': true};
        });
        _progressWrites = op.then<void>((_) {}, onError: (Object _) {});
        final data = await op;
        if (data == null) {
          await _error(response, 409, 'Registration or book changed.');
        } else {
          await _json(response, data);
        }
        return;
      }
      if (options.syncProgress && parts.length == 5 && parts[4] == 'passages') {
        Annotations? changes;
        if (request.method == 'POST') {
          if (request.contentLength > Annotations.maxBytes) {
            throw const _BodyTooLarge();
          }
          bodyReader = StreamIterator<List<int>>(request);
          final bytes = await _smallBody(
            bodyReader,
            limit: Annotations.maxBytes,
          );
          bodyComplete = true;
          changes = Annotations.parse(jsonDecode(utf8.decode(bytes)));
          for (final mark in changes.records.values.whereType<Passage>()) {
            // A text-only bookmark carries a block range and no media time.
            if (!book.format.audio) {
              if (!mark.highlight || mark.track != 0 || mark.ms != 0) {
                throw const FormatException('Invalid ebook location');
              }
              continue;
            }
            if (!book.format.text && mark.highlight) {
              throw const FormatException('Audiobooks have no text ranges');
            }
            if (mark.track >= book.durations.length ||
                (book.durations[mark.track] > 0 &&
                    mark.ms > book.durations[mark.track] + 2000)) {
              throw const FormatException('Invalid location');
            }
          }
        } else if (request.method != 'GET') {
          await _method(response, 'GET, POST');
          return;
        }
        final operation = _progressWrites.then((_) async {
          final file = File(
            p.join(privateDirectory.path, 'passages-${book.revision}.json'),
          );
          var data = const Annotations.empty();
          if (await file.exists()) {
            if (await file.length() > Annotations.maxBytes) {
              throw const FileSystemException('Invalid saved passages');
            }
            data = Annotations.parse(jsonDecode(await file.readAsString()));
          }
          if (!await _index.isCurrent(book) ||
              !_auth.accepts(
                _header(request, HttpHeaders.authorizationHeader),
              )) {
            return null;
          }
          if (changes != null) {
            final next = data.merge(changes);
            if (jsonEncode(data) != jsonEncode(next)) {
              await privateAtomicWrite(file, jsonEncode(next));
            }
            data = next;
          }
          return data;
        });
        _progressWrites = operation.then<void>((_) {}, onError: (Object _) {});
        final data = await operation;
        if (data == null) {
          await _error(response, 409, 'Registration or book changed.');
        } else {
          await _json(response, data.toJson());
        }
        return;
      }
      if (options.syncProgress && parts.length == 5 && parts[4] == 'progress') {
        Map<String, dynamic>? update;
        if (request.method == 'POST') {
          if (request.headers.contentLength > 4096) throw const _BodyTooLarge();
          bodyReader = StreamIterator<List<int>>(request);
          final raw = await _smallBody(bodyReader);
          bodyComplete = true;
          final data = jsonDecode(utf8.decode(raw));
          if (data is! Map<String, dynamic> ||
              !_validPosition(data, book, writing: true)) {
            throw const FormatException('Invalid position');
          }
          update = data;
        } else if (request.method != 'GET') {
          await _method(response, 'GET, POST');
          return;
        }
        // Serialize the compare-and-set including persistence. Slow network
        // peers never hold the queue while sending or receiving bytes.
        final result = _progressWrites.then(
          (_) => _progress(request, book, update),
        );
        _progressWrites = result.then<void>((_) {}, onError: (Object _) {});
        final value = await result;
        if (value == null) {
          await _error(response, 409, 'Registration or book changed.');
        } else {
          await _json(response, value);
        }
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        await _method(response, 'GET, HEAD');
        return;
      }
      if (parts.length == 5 &&
          parts[4] == 'reading-index' &&
          book.readingDigest != null) {
        await _file(
          request,
          book.readingIndex,
          book.readingDigest!,
          'application/octet-stream',
          book.readingBytes,
        );
      } else if (parts.length == 5 && parts[4] == 'manifest') {
        await _file(
          request,
          book.manifest,
          book.revision,
          'application/json; charset=utf-8',
          book.manifestBytes,
        );
      } else if (parts.length == 5 && parts[4] == 'package') {
        await _file(
          request,
          book.package,
          book.revision,
          'application/octet-stream',
          book.packageBytes,
        );
      } else if (parts.length >= 6 && parts[4] == 'assets') {
        final asset = parts.skip(5).join('/');
        safeBookPath(asset);
        if (!book.assets.containsKey(asset)) {
          await _error(response, 404, 'Unknown book asset.');
          return;
        }
        await _file(
          request,
          book.asset(asset),
          book.revision,
          _mime(asset),
          book.assets[asset]!,
          offset: book.assetOffsets[asset] ?? 0,
          containerBytes: book.assetOffsets.containsKey(asset)
              ? book.packageBytes
              : null,
        );
      } else {
        await _error(response, 404, 'Unknown resource.');
      }
    } on UploadFailure catch (e) {
      if (e.limit case final limit?) {
        response.headers.set('x-dobooks-limit', limit.name);
      }
      response.persistentConnection = false;
      await _tryError(response, e.status, 'Upload could not be accepted.');
    } on _BodyTooLarge {
      response.persistentConnection = false;
      await _tryError(response, 413, 'Request is too large.');
    } on FormatException {
      await _tryError(response, 400, 'Invalid request.');
    } on TimeoutException {
      response.persistentConnection = false;
      await _tryError(response, 408, 'Request timed out.');
    } on HttpException {
      await _tryError(response, 400, 'Invalid request.');
    } on SocketException {
      // A disconnected/cancelled reader is not a server failure.
    } catch (_) {
      await _tryError(response, 500, 'Library request failed.');
    } finally {
      try {
        await response.close();
      } catch (_) {}
      // Cancelling HttpRequest before flushing its response can close the
      // connection before the client receives pairing/error headers.
      if (!bodyComplete && bodyReader != null) {
        try {
          await bodyReader.cancel();
        } catch (_) {}
      }
    }
  }

  bool _validPosition(
    Map<String, dynamic> data,
    IndexedBook book, {
    required bool writing,
  }) {
    final version = data['version'],
        track = data['track'],
        ms = data['positionMs'];
    return version is int &&
        version >= (writing ? 0 : 1) &&
        version < 0x1fffffffffffff &&
        track is int &&
        track >= 0 &&
        track < book.durations.length &&
        ms is int &&
        ms >= 0 &&
        ms <= book.durations[track];
  }

  Future<Map<String, dynamic>?> _progress(
    HttpRequest request,
    IndexedBook book,
    Map<String, dynamic>? update,
  ) async {
    final file = File(
      p.join(privateDirectory.path, 'position-${book.revision}.json'),
    );
    Map<String, dynamic> current = {'version': 0};
    if (await file.exists()) {
      final saved = jsonDecode(await file.readAsString());
      if (saved is! Map<String, dynamic> ||
          !_validPosition(saved, book, writing: false)) {
        throw const FileSystemException('Invalid position record');
      }
      current = saved;
    }
    if (!await _index.isCurrent(book) ||
        !_auth.accepts(_header(request, HttpHeaders.authorizationHeader))) {
      return null;
    }
    if (update == null) return current;
    // Retries after lost replies are idempotent.
    if (update['track'] == current['track'] &&
        update['positionMs'] == current['positionMs']) {
      return {...current, 'accepted': true};
    }
    if (update['version'] != current['version']) {
      return {...current, 'accepted': false};
    }
    final next = <String, dynamic>{
      'version': (current['version'] as int) + 1,
      'track': update['track'],
      'positionMs': update['positionMs'],
      // Use a device category instead of a personal computer or account name.
      if (const ['PC', 'Tablet', 'Phone'].contains(update['device']))
        'device': update['device'],
      'savedAt': DateTime.now().millisecondsSinceEpoch,
    };
    await privateAtomicWrite(file, jsonEncode(next));
    return {...next, 'accepted': true};
  }

  Future<void> _file(
    HttpRequest request,
    File file,
    String revision,
    String mime,
    int length, {
    int offset = 0,
    int? containerBytes,
  }) async {
    final epoch = _authEpoch;
    if (!_auth.accepts(_header(request, HttpHeaders.authorizationHeader))) {
      await _error(request.response, 401, 'Authentication required.');
      return;
    }
    final response = request.response;
    final size = await file.length();
    if (size != (containerBytes ?? length) ||
        offset < 0 ||
        offset > size - length) {
      await _error(response, 500, 'Cached content is unavailable.');
      return;
    }
    final etag = '"$revision"';
    response.headers.set(HttpHeaders.etagHeader, etag);
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(HttpHeaders.contentTypeHeader, mime);
    final rangeHeader = _header(request, HttpHeaders.rangeHeader);
    final ifRange = _header(request, HttpHeaders.ifRangeHeader);
    ByteRange? range;
    if (rangeHeader != null && (ifRange == null || ifRange == etag)) {
      try {
        range = ByteRange.parse(rangeHeader, length);
      } on FormatException {
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
        response.statusCode = 416;
        response.contentLength = 0;
        return;
      }
    }
    if (range != null) {
      response.statusCode = 206;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes ${range.start}-${range.end}/$length',
      );
      response.contentLength = range.length;
    } else {
      response.contentLength = length;
    }
    if (request.method == 'HEAD') return;
    // addStream preserves backpressure. A short/error/cancelled transfer must
    // abort the connection, never masquerade as a successful media EOF.
    var sent = 0;
    try {
      await response.addStream(
        file
            .openRead(
              offset + (range?.start ?? 0),
              offset + (range == null ? length : range.end + 1),
            )
            .map((chunk) {
              if (_stopping || epoch != _authEpoch) {
                throw const HttpException('Transfer cancelled.');
              }
              sent += chunk.length;
              return chunk;
            }),
      );
      if (sent != (range?.length ?? length)) {
        throw const HttpException('Truncated cached media.');
      }
    } catch (_) {
      try {
        (await response.detachSocket(writeHeaders: false)).destroy();
      } catch (_) {
        try {
          await response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> stop() => _stopped ??= _stop();

  Future<void> _stop() async {
    _stopping = true;
    await _http.close(force: true);
    for (final response in _responses.toList()) {
      try {
        await response.close();
      } catch (_) {}
    }
    await Future.wait(_requests.toList());
    try {
      _uploads?.suspend();
      await _index.close();
    } finally {
      await _auth.close();
    }
  }
}

class _BodyTooLarge implements Exception {
  const _BodyTooLarge();
}

Future<List<int>> _smallBody(
  StreamIterator<List<int>> iterator, {
  int limit = 4096,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  final body = <int>[];
  while (true) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Pairing body timed out.');
    }
    if (!await iterator.moveNext().timeout(remaining)) break;
    final chunk = iterator.current;
    if (body.length + chunk.length > limit) throw const _BodyTooLarge();
    body.addAll(chunk);
  }
  return body;
}

String? _header(HttpRequest request, String name) {
  final values = request.headers[name];
  if (values == null) return null;
  if (values.length != 1) throw const FormatException('Repeated header.');
  return values.single;
}

Future<void> _method(HttpResponse response, String allowed) async {
  response.headers.set(HttpHeaders.allowHeader, allowed);
  await _error(response, 405, 'Method not allowed.');
}

Future<void> _error(HttpResponse response, int status, String message) =>
    _json(response, {'error': message}, status: status);
Future<void> _tryError(
  HttpResponse response,
  int status,
  String message,
) async {
  try {
    await _error(response, status, message);
  } catch (_) {}
}

Future<void> _json(
  HttpResponse response,
  Object value, {
  int status = 200,
}) async {
  final bytes = utf8.encode(jsonEncode(value));
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  response.contentLength = bytes.length;
  response.add(bytes);
}

String _mime(String path) => switch (p.extension(path).toLowerCase()) {
  '.mp3' => 'audio/mpeg',
  '.m4a' || '.m4b' || '.mp4' => 'audio/mp4',
  '.wav' => 'audio/wav',
  '.flac' => 'audio/flac',
  '.ogg' || '.oga' => 'audio/ogg',
  '.opus' => 'audio/ogg',
  '.aac' => 'audio/aac',
  '.png' => 'image/png',
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.webp' => 'image/webp',
  '.gif' => 'image/gif',
  '.svg' => 'image/svg+xml',
  _ => 'application/octet-stream',
};
