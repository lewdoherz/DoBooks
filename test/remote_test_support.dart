import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:audiosubs_reader/remote_models.dart';
import 'package:crypto/crypto.dart' as crypto;

Map<String, dynamic> remoteManifest({String id = 'remote-book'}) => {
  'schemaVersion': 1,
  'id': id,
  'title': 'Remote reading',
  'author': 'Author',
  'blocks': [
    {
      'id': 'p1',
      'chapter': 'One',
      'kind': 'p',
      'runs': [
        {'text': 'Hello world.'},
      ],
    },
    {
      'id': 'image1',
      'chapter': 'One',
      'kind': 'image',
      'runs': [],
      'image': 'images/cover.png',
    },
  ],
  'tracks': [
    {'path': 'audio/track.wav', 'title': 'One', 'durationMs': 4000},
  ],
  'cues': [
    {
      'track': 0,
      'startMs': 100,
      'endMs': 600,
      'blockId': 'p1',
      'start': 0,
      'end': 5,
    },
  ],
  'alignment': {'warnings': []},
};

class RemoteFixture {
  static const token = 'test-secret-bearer-never-in-native-url';
  late HttpServer _server;
  late Map<String, dynamic> manifest;
  late List<int> packageBytes;
  late RemoteBookEntry entry;
  final audio = List<int>.generate(128, (index) => index);
  final image = <int>[137, 80, 78, 71, 13, 10, 26, 10];
  String identity = 'fixture-server';
  String? pairIdentity;
  bool authorized = true;
  Uri? redirectBooks;
  Uri? redirectAssets;
  List<int>? transmittedPackage;
  String? packageEtag;
  bool truncatePackage = false;
  bool rangePackages = false;
  bool corruptRange = false;
  String? packageRange;
  String? packageIfRange;
  bool truncateAudio = false;
  bool duplicateCatalog = false;
  bool missingImage = false;
  int infoRequests = 0,
      authorizedRequests = 0,
      packageRequests = 0,
      assetRequests = 0,
      pairRequests = 0;
  String? lastRange, lastIfRange, lastAssetAuthorization;
  String? pairedDeviceName;
  Completer<void>? packageGate;
  final packageStarted = Completer<void>();
  final audioStarted = Completer<void>();
  Completer<void>? audioGate;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    setPackage(remoteManifest());
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  void setPackage(
    Map<String, dynamic> book, {
    String? extraPath,
    bool withAudio = true,
  }) {
    manifest = book;
    final metadata = utf8.encode(jsonEncode(book));
    final archive = Archive()..add(ArchiveFile.bytes('book.json', metadata));
    var expanded = metadata.length;
    if (withAudio) {
      archive.add(ArchiveFile.bytes('audio/track.wav', audio));
      expanded += audio.length;
    }
    archive.add(ArchiveFile.bytes('images/cover.png', image));
    expanded += image.length;
    if (extraPath != null) {
      archive.add(ArchiveFile.bytes(extraPath, [42]));
      expanded++;
    }
    packageBytes = ZipEncoder().encode(archive);
    final hash = crypto.sha256.convert(packageBytes).toString();
    entry = RemoteBookEntry(
      id: book['id'] as String,
      title: book['title'] as String,
      author: book['author'] as String,
      revision: hash,
      sha256: hash,
      packageBytes: packageBytes.length,
      expandedBytes: expanded,
      coverPath: 'images/cover.png',
    );
  }

  Future<void> _json(HttpResponse response, Map<String, dynamic> value) async {
    final bytes = utf8.encode(jsonEncode(value));
    response.headers.contentType = ContentType.json;
    response.contentLength = bytes.length;
    response.add(bytes);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/v1/info') {
        infoRequests++;
        await _json(response, {
          'protocol': 1,
          'serverId': identity,
          'name': 'Fixture',
        });
        return;
      }
      if (path == '/v1/pair') {
        pairRequests++;
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        pairedDeviceName = body['deviceName'] as String?;
        if (body['code'] != '123456') {
          response.statusCode = 401;
        } else {
          await _json(response, {
            'token': token,
            'serverId': pairIdentity ?? identity,
          });
        }
        return;
      }
      if (!authorized ||
          request.headers.value(HttpHeaders.authorizationHeader) !=
              'Bearer $token') {
        response.statusCode = 401;
        return;
      }
      authorizedRequests++;
      if (path == '/v1/books') {
        if (redirectBooks != null) {
          response.statusCode = 302;
          response.headers.set(
            HttpHeaders.locationHeader,
            redirectBooks.toString(),
          );
          return;
        }
        await _json(response, {
          'books': [entry.toJson(), if (duplicateCatalog) entry.toJson()],
          'warnings': [],
        });
        return;
      }
      final prefix = '/v1/books/${entry.id}/${entry.revision}';
      if (path == '$prefix/manifest') {
        await _json(response, manifest);
      } else if (path == '$prefix/package') {
        packageRequests++;
        response.headers.set(
          HttpHeaders.etagHeader,
          packageEtag ?? '"${entry.revision}"',
        );
        response.headers.contentType = ContentType('application', 'zip');
        var start = 0;
        packageRange = request.headers.value(HttpHeaders.rangeHeader);
        packageIfRange = request.headers.value(HttpHeaders.ifRangeHeader);
        if (rangePackages) {
          response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          if (packageRange != null) {
            start = int.parse(
              packageRange!.substring(6, packageRange!.length - 1),
            );
            response.statusCode = HttpStatus.partialContent;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes ${corruptRange ? 0 : start}-${entry.packageBytes - 1}/${entry.packageBytes}',
            );
          }
        }
        response.contentLength = entry.packageBytes - start;
        await response.flush();
        if (!packageStarted.isCompleted) packageStarted.complete();
        await packageGate?.future;
        final bytes = (transmittedPackage ?? packageBytes).sublist(start);
        if (truncatePackage) {
          final socket = await response.detachSocket();
          socket.add(bytes.sublist(0, bytes.length ~/ 2));
          await socket.flush();
          socket.destroy();
        } else {
          response.add(bytes);
        }
      } else if (path.startsWith('$prefix/assets/')) {
        assetRequests++;
        lastRange = request.headers.value(HttpHeaders.rangeHeader);
        lastIfRange = request.headers.value(HttpHeaders.ifRangeHeader);
        lastAssetAuthorization = request.headers.value(
          HttpHeaders.authorizationHeader,
        );
        if (redirectAssets != null) {
          response.statusCode = 307;
          response.headers.set(
            HttpHeaders.locationHeader,
            redirectAssets.toString(),
          );
          return;
        }
        final asset = path.substring('$prefix/assets/'.length);
        if (asset != 'audio/track.wav' && asset != 'images/cover.png') {
          response.statusCode = 404;
          return;
        }
        if (asset == 'images/cover.png' && missingImage) {
          response.statusCode = 404;
          return;
        }
        final bytes = asset.startsWith('audio/') ? audio : image;
        final etag = '"${entry.revision}"';
        response.headers.set(HttpHeaders.etagHeader, etag);
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.contentType = asset.startsWith('audio/')
            ? ContentType('audio', 'wav')
            : ContentType('image', 'png');
        var start = 0, end = bytes.length - 1;
        final range = lastRange;
        if (range != null && (lastIfRange == null || lastIfRange == etag)) {
          final parts = range.substring(6).split('-');
          if (parts.first.isEmpty) {
            start = bytes.length - int.parse(parts.last);
            if (start < 0) start = 0;
          } else {
            start = int.parse(parts.first);
            if (parts.last.isNotEmpty) end = int.parse(parts.last);
          }
          if (start >= bytes.length || start > end) {
            response.statusCode = 416;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${bytes.length}',
            );
            response.contentLength = 0;
            return;
          }
          if (end >= bytes.length) end = bytes.length - 1;
          response.statusCode = 206;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${bytes.length}',
          );
        }
        response.contentLength = end - start + 1;
        if (request.method != 'HEAD') {
          await response.flush();
          if (!audioStarted.isCompleted) audioStarted.complete();
          await audioGate?.future;
          if (truncateAudio && asset.startsWith('audio/')) {
            final socket = await response.detachSocket();
            socket.add(bytes.sublist(start, start + (end - start + 1) ~/ 2));
            await socket.flush();
            socket.destroy();
          } else {
            response.add(bytes.sublist(start, end + 1));
          }
        }
      } else {
        response.statusCode = 404;
      }
    } catch (_) {
      // Intentional test client disconnects and truncated fixture sockets.
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (packageGate != null && !packageGate!.isCompleted) {
      packageGate!.complete();
    }
    if (audioGate != null && !audioGate!.isCompleted) audioGate!.complete();
    await _server.close(force: true);
  }
}
