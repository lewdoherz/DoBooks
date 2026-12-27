import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'book.dart';
import 'remote_models.dart';

String remoteNonce() {
  final random = Random.secure();
  return base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

RemoteLibraryException remoteHttpFailure(int status) {
  switch (status) {
    case 401:
    case 403:
      return const RemoteLibraryException(
        'unauthorized',
        'This device is not authorized. Pair again with the server.',
      );
    case 409:
      return const RemoteLibraryException(
        'revision',
        'This book changed on the server. Refresh the catalog.',
      );
    case 404:
      return const RemoteLibraryException(
        'missing',
        'The requested book or server endpoint is no longer available.',
      );
    default:
      if (status >= 300 && status < 400) {
        return const RemoteLibraryException(
          'redirect',
          'Server redirects are not permitted. Check the configured address.',
        );
      }
      return const RemoteLibraryException(
        'network',
        'The server could not complete this request.',
      );
  }
}

/// Every caller owns its client so cancellation disconnects only its operation.
class RemoteTransport {
  static HttpClient client() => HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = 4;

  static Uri endpoint(RemoteServerConfig server, List<String> path) =>
      remoteOrigin(
        server.baseUrl,
        allowHttp: server.allowHttp,
      ).replace(pathSegments: path);

  // Only the TCP destination changes. TLS still authenticates the paired
  // hostname and the original HTTPS URI supplies SNI and the Host header.
  static Future<ConnectionTask<Socket>> _directTls(
    Uri uri,
    String address,
  ) async {
    final connect = await Socket.startConnect(
      InternetAddress(address),
      uri.port,
    );
    Socket? active;
    var cancelled = false;
    final secure = connect.socket.then<Socket>((socket) async {
      active = socket;
      try {
        if (cancelled) throw const SocketException('Cancelled');
        active = await SecureSocket.secure(socket, host: uri.host);
        if (cancelled) throw const SocketException('Cancelled');
        return active!;
      } catch (_) {
        active?.destroy();
        rethrow;
      }
    });
    return ConnectionTask.fromSocket<Socket>(secure, () {
      cancelled = true;
      connect.cancel();
      active?.destroy();
    });
  }

  static Future<HttpClientResponse> request(
    HttpClient client,
    RemoteServerConfig server,
    List<String> path, {
    String method = 'GET',
    bool authenticated = true,
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
    void Function(HttpClientRequest request)? onRequest,
    Stream<List<int>>? data,
    int? size,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      final target = endpoint(server, path);
      final ip = server.connectIp;
      if (ip != null && target.scheme == 'https') {
        client.connectionFactory = (uri, proxy, port) {
          if (uri.origin != target.origin || proxy != null) {
            throw const SocketException('Unexpected destination');
          }
          return _directTls(uri, ip);
        };
      }
      final request = await client
          .openUrl(method, target)
          .timeout(const Duration(seconds: 15));
      onRequest?.call(request);
      request.followRedirects = false;
      if (path.length == 2 && path.last == 'books') {
        request.headers.set('X-DoBooks-Standalone', '1');
      }
      request.headers.set(
        HttpHeaders.acceptEncodingHeader,
        client.autoUncompress && path.lastOrNull == 'manifest'
            ? 'gzip'
            : 'identity',
      );
      if (authenticated) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${server.token}',
        );
      }
      headers.forEach(request.headers.set);
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      if (data != null) {
        request.headers.contentType = ContentType.binary;
        request.contentLength = size!;
        await request.addStream(data).timeout(timeout);
      }
      return await request.close().timeout(timeout);
    } catch (_) {
      throw const RemoteLibraryException(
        'network',
        'Cannot connect securely to this server. Check its address, connection and certificate.',
      );
    }
  }

  static Future<Map<String, dynamic>> json(
    HttpClient client,
    RemoteServerConfig server,
    List<String> path, {
    bool authenticated = true,
    Map<String, dynamic>? body,
    int maximumBytes = 16 * 1024 * 1024,
  }) async {
    final response = await request(
      client,
      server,
      path,
      authenticated: authenticated,
      method: body == null ? 'GET' : 'POST',
      body: body,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw remoteHttpFailure(response.statusCode);
    }
    return readJson(response, maximumBytes);
  }

  static Future<Map<String, dynamic>> readJson(
    HttpClientResponse response,
    int maximumBytes,
  ) async {
    if (response.contentLength > maximumBytes) {
      throw const RemoteLibraryException(
        'protocol',
        'Server metadata is too large.',
      );
    }
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        if (bytes.length + chunk.length > maximumBytes) {
          throw const RemoteLibraryException(
            'protocol',
            'Server metadata is too large.',
          );
        }
        bytes.add(chunk);
      }
      final result = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (result is! Map<String, dynamic>) {
        throw const FormatException();
      }
      return result;
    } on RemoteLibraryException {
      rethrow;
    } catch (_) {
      throw const RemoteLibraryException(
        'protocol',
        'The server returned invalid or incomplete metadata.',
      );
    }
  }
}

/// Native players receive only an unguessable, token-free loopback URL.
/// Each bridge is restricted to a single validated manifest's referenced assets.
class RemoteMediaBridge {
  final HttpServer _server;
  final HttpClient _client;
  final RemoteServerConfig _config;
  final RemoteBookEntry _entry;
  final Map<String, String> _paths;
  final Set<String> _audioPaths;
  final Map<String, Uri> mediaUris;
  final Set<HttpClientRequest> _upstream = {};
  final StreamController<String> _errors = StreamController<String>.broadcast(
    sync: true,
  );
  Stream<String> get errors => _errors.stream;

  void _report(String message) {
    if (!_closed) _errors.add(message);
  }

  StreamSubscription<HttpRequest>? _subscription;
  Future<void> Function(HttpClient)? _verifySource;
  Future<void>? _checking;
  // Offline reading opens a local bridge without contacting the server.
  // Check identity just before its first request for protected audio.
  Future<void> _beforeStreaming() async {
    final check = _verifySource;
    if (check == null) return;
    try {
      await (_checking ??= check(_client));
      _verifySource = null;
    } finally {
      _checking = null;
    }
  }

  int _active = 0;
  bool _closed = false;

  RemoteMediaBridge._(
    this._server,
    this._client,
    this._config,
    this._entry,
    this._paths,
    this._audioPaths,
    this.mediaUris,
  );

  static Future<RemoteMediaBridge> open(
    RemoteServerConfig config,
    RemoteBookEntry entry,
    ReaderBook book, {
    Future<void> Function(HttpClient)? verifySource,
  }) async {
    final paths = <String>{
      ...book.tracks.map((track) => safeBookPath(track.path)),
      ...book.blocks
          .where((block) => block.image != null)
          .map((block) => safeBookPath(block.image!)),
    };
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final nonce = remoteNonce();
    final mapping = <String, String>{};
    final uris = <String, Uri>{};
    for (final asset in paths) {
      final path = '/$nonce/${mapping.length}';
      mapping[path] = asset;
      uris[asset] = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: path,
      );
    }
    final bridge = RemoteMediaBridge._(
      server,
      RemoteTransport.client(),
      config,
      entry,
      Map.unmodifiable(mapping),
      Set.unmodifiable(book.tracks.map((track) => track.path)),
      Map.unmodifiable(uris),
    );
    bridge._verifySource = verifySource;
    bridge._subscription = server.listen(
      bridge._handle,
      onError: (Object _) {},
    );
    return bridge;
  }

  Future<void> _handle(HttpRequest incoming) async {
    final response = incoming.response;
    HttpClientRequest? upstream;
    var counted = false;
    var bodyStarted = false;
    var clientGone = false;
    var requestPending = false;
    var upstreamFailed = false;
    var isAudio = false;
    try {
      final asset = _paths[incoming.uri.path];
      if (_closed ||
          asset == null ||
          incoming.uri.hasQuery ||
          (incoming.method != 'GET' && incoming.method != 'HEAD')) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      isAudio = _audioPaths.contains(asset);
      if (_active >= 4) {
        response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final range = incoming.headers.value(HttpHeaders.rangeHeader);
      final ifRange = incoming.headers.value(HttpHeaders.ifRangeHeader);
      if (range != null &&
          (range.length > 100 ||
              !RegExp(r'^bytes=(\d+-\d*|-\d+)$').hasMatch(range))) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return;
      }
      if (ifRange != null && ifRange.length > 200) {
        response.statusCode = HttpStatus.badRequest;
        return;
      }
      _active++;
      counted = true;
      requestPending = true;
      await _beforeStreaming();
      if (_closed) return;
      final result = await RemoteTransport.request(
        _client,
        _config,
        [
          'v1',
          'books',
          _entry.id,
          _entry.revision,
          'assets',
          ...asset.split('/'),
        ],
        method: incoming.method,
        headers: {
          HttpHeaders.rangeHeader: ?range,
          HttpHeaders.ifRangeHeader: ?ifRange,
        },
        onRequest: (request) {
          upstream = request;
          _upstream.add(request);
          if (_closed) request.abort();
          response.done.then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {
              clientGone = true;
              request.abort();
            },
          );
        },
      );
      requestPending = false;
      if (![200, 206, 416, 401, 403, 404, 409].contains(result.statusCode)) {
        if (isAudio && !clientGone) {
          _report(remoteHttpFailure(result.statusCode).message);
        }
        response.statusCode = HttpStatus.badGateway;
        upstream?.abort();
        return;
      }
      response.statusCode = result.statusCode;
      // Error bodies are never forwarded: they may expose upstream diagnostics.
      if (![200, 206, 416].contains(result.statusCode)) {
        if (isAudio && !clientGone) {
          _report(remoteHttpFailure(result.statusCode).message);
        }
        upstream?.abort();
        return;
      }
      if ((result.statusCode == 200 || result.statusCode == 206) &&
          (result.contentLength < 0 ||
              result.headers.value(HttpHeaders.etagHeader) !=
                  '"${_entry.revision}"')) {
        if (isAudio && !clientGone) {
          _report(
            'Remote media changed or returned an invalid length. Refresh the catalog.',
          );
        }
        response.statusCode = HttpStatus.badGateway;
        upstream?.abort();
        return;
      }
      for (final name in [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.etagHeader,
        HttpHeaders.lastModifiedHeader,
      ]) {
        final value = result.headers.value(name);
        if (value != null) response.headers.set(name, value);
      }
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (result.statusCode == 416) {
        response.contentLength = 0;
        upstream?.abort();
        return;
      }
      if (result.contentLength >= 0) {
        response.contentLength = result.contentLength;
      }
      if (incoming.method == 'HEAD') {
        await result.drain<void>().timeout(const Duration(seconds: 30));
      } else {
        bodyStarted = true;
        Stream<List<int>> checked() async* {
          var received = 0;
          try {
            await for (final chunk in result.timeout(
              const Duration(seconds: 30),
            )) {
              received += chunk.length;
              if (received > result.contentLength) {
                throw const FormatException();
              }
              yield chunk;
            }
            if (received != result.contentLength) throw const FormatException();
          } catch (_) {
            // Closing the bridge interrupts an in-flight response body. Do
            // not forward that cancellation to a disconnected player socket.
            if (_closed || clientGone) return;
            upstreamFailed = true;
            rethrow;
          }
        }

        await response.addStream(checked());
      }
    } catch (_) {
      // Give the downstream socket's done callback a turn before classifying
      // an error: seeking/closing a native player is not an upstream failure.
      await Future<void>.delayed(Duration.zero);
      if (isAudio && !clientGone && (requestPending || upstreamFailed)) {
        _report(
          'Remote media was interrupted. Check the connection and reopen the book.',
        );
      }
      upstream?.abort();
      // An incomplete successful body must fail at the native player, not look
      // like a valid silent/empty audio file.
      if (bodyStarted) {
        try {
          final socket = await response.detachSocket();
          socket.destroy();
        } catch (_) {}
      } else {
        try {
          response.statusCode = HttpStatus.badGateway;
        } catch (_) {}
      }
    } finally {
      if (upstream != null) _upstream.remove(upstream);
      if (counted) _active--;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final request in _upstream.toList()) {
      request.abort();
    }
    _upstream.clear();
    _client.close(force: true);
    await _server.close(force: true);
    await _subscription?.cancel();
    await _errors.close();
  }
}
