import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';

Map<String, dynamic> serverManifest({
  String id = 'lan-book',
  String title = 'LAN book',
  String author = 'Public domain',
}) => {
  'schemaVersion': 1,
  'id': id,
  'title': title,
  'author': author,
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
      'id': 'cover',
      'chapter': 'One',
      'kind': 'image',
      'runs': [],
      'image': 'images/cover.png',
    },
  ],
  'tracks': [
    {'path': 'audio/one.mp3', 'title': 'One', 'durationMs': 4000},
  ],
  'cues': [
    {
      'track': 0,
      'startMs': 0,
      'endMs': 1000,
      'blockId': 'p1',
      'start': 0,
      'end': 5,
    },
  ],
  'alignment': {'coverage': 1.0},
  'extraPreservedField': 'original manifest',
};

Future<File> serverPackage(
  Directory directory, {
  String filename = 'one.abook',
  String id = 'lan-book',
  String title = 'LAN book',
  String author = 'Public domain',
  String? extraPath,
  bool audio = true,
  bool storedAudio = false,
  int manifestPadding = 0,
}) async {
  final archive = Archive()
    ..add(
      ArchiveFile.string(
        'book.json',
        jsonEncode({
          ...serverManifest(id: id, title: title, author: author),
          if (manifestPadding > 0) 'extraPreservedField': 'x' * manifestPadding,
        }),
      ),
    )
    ..add(ArchiveFile.bytes('images/cover.png', [137, 80, 78, 71]));
  if (audio) {
    archive.add(
      ArchiveFile.bytes('audio/one.mp3', List.generate(16, (i) => i))
        ..compression = storedAudio
            ? CompressionType.none
            : CompressionType.deflate,
    );
  }
  if (extraPath != null) {
    archive.add(ArchiveFile.string(extraPath, 'not a public asset'));
  }
  final file = File('${directory.path}/$filename');
  await file.writeAsBytes(ZipEncoder().encode(archive), flush: true);
  return file;
}

class WireResponse {
  final int status;
  final Map<String, List<String>> headers;
  final List<int> bytes;
  WireResponse(this.status, this.headers, this.bytes);
  dynamic get json => jsonDecode(utf8.decode(bytes));
  String? header(String name) => headers[name]?.join(', ');
}

Future<WireResponse> wire(
  HttpClient client,
  int port,
  String path, {
  String method = 'GET',
  String? token,
  Map<String, String> headers = const {},
  Object? body,
}) async {
  final request = await client
      .openUrl(method, Uri.parse('http://127.0.0.1:$port$path'))
      .timeout(const Duration(seconds: 10));
  request.followRedirects = false;
  if (token != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
  headers.forEach(request.headers.set);
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
  }
  final response = await request.close().timeout(const Duration(seconds: 10));
  final fields = <String, List<String>>{};
  response.headers.forEach((name, values) => fields[name] = List.of(values));
  final bytes = await response
      .fold<List<int>>([], (all, chunk) => all..addAll(chunk))
      .timeout(const Duration(seconds: 10));
  return WireResponse(response.statusCode, fields, bytes);
}

// Widget tests install a fake HttpClient by default. These protocol/lifecycle
// tests intentionally exercise actual loopback sockets instead.
class _ServerHttpOverrides extends HttpOverrides {}

HttpClient serverTestClient() => HttpOverrides.runWithHttpOverrides(
  () => HttpClient(),
  _ServerHttpOverrides(),
);
