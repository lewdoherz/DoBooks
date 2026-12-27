import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'branding.dart';
import 'book_names.dart';
import 'cover_import.dart';

class CatalogWork {
  final String key, title, author;
  final int? year, cover, editions;
  const CatalogWork({
    required this.key,
    required this.title,
    required this.author,
    this.year,
    this.cover,
    this.editions,
  });
  static final _key = RegExp(r'^/works/OL[0-9]{1,14}W$');
  static int? coverId(dynamic id) =>
      id is int && id > 0 && id < 1000000000 ? id : null;
  static String _text(Object? s) => s is String && s.length <= 512
      ? s.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim()
      : '';
  static List<CatalogWork> parse(Map<String, dynamic> data) {
    final docs = data['docs'];
    if (docs is! List) throw const FormatException();
    final found = <String, CatalogWork>{};
    for (final doc in docs.whereType<Map>()) {
      final key = doc['key'], name = _text(doc['title']);
      if (key is! String || !_key.hasMatch(key) || name.isEmpty) continue;
      final authors = doc['author_name'],
          year = doc['first_publish_year'],
          count = doc['edition_count'];
      final by = authors is List
          ? authors.map(_text).where((s) => s.isNotEmpty).take(10).join(', ')
          : '';
      found[key] = CatalogWork(
        key: key,
        title: name,
        author: by.length <= 512 ? by : '',
        cover: coverId(doc['cover_i']),
        year: year is int && year > 0 && year < 3000 ? year : null,
        editions: count is int && count > 0 && count < 10000000 ? count : null,
      );
      if (found.length == 6) break;
    }
    return found.values.toList();
  }

  bool matches(String t, String a) =>
      catalogName(title) == catalogName(t) &&
      (catalogName(a).isEmpty || catalogName(author) == catalogName(a));
  String get summary => [
    if (year != null) 'First published $year',
    if (editions != null) '$editions ${editions == 1 ? "edition" : "editions"}',
  ].join(' · ');
}

class CatalogFailure implements Exception {
  const CatalogFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Device-only preference. Opening a library or a reader never triggers a query.
class LookupSetting {
  final File file;
  LookupSetting(Directory root)
    : file = File('${root.parent.path}/open-library-lookup');
  LookupSetting.imports(Directory root)
    : file = File('${root.parent.path}/open-library-imports');
  Future<bool> read() async {
    try {
      return await file.exists() && await file.readAsString() == 'on';
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<void> write(bool enabled) async {
    if (enabled) {
      await file.parent.create(recursive: true);
      await file.writeAsString('on', flush: true);
    } else if (await file.exists()) {
      await file.delete();
    }
  }
}

typedef FetchCatalog = Future<Uint8List> Function(Uri url, int maxBytes);

/// No device credentials, cookies, package files or server information.
class OpenLibrary {
  OpenLibrary({FetchCatalog? fetch}) : _override = fetch;
  final FetchCatalog? _override;
  final _client = HttpClient()
    ..userAgent = 'DoBooks/$appVersion (+https://github.com/lewdoherz/DoBooks)'
    ..connectionTimeout = const Duration(seconds: 9);
  static final _cache = <Uri, ({DateTime expires, Uint8List bytes})>{};
  static DateTime _next = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;
  void close() {
    _closed = true;
    _client.close(force: true);
  }

  static bool allowed(Uri uri) {
    final host = uri.host;
    return uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        (host == 'openlibrary.org' ||
            host == 'covers.openlibrary.org' ||
            host == 'archive.org' ||
            host.endsWith('.archive.org'));
  }

  static const unavailable = CatalogFailure(
    'Open Library is unavailable. Check your connection or try again later.',
  );
  Future<Uint8List> _fetch(Uri uri, int maxBytes) async {
    if (_closed) throw unavailable;
    if (_override != null) return _override(uri, maxBytes);
    final cached = _cache.remove(uri);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _cache[uri] = cached;
      return cached.bytes;
    }
    while (_next.isAfter(DateTime.now())) {
      await Future<void>.delayed(_next.difference(DateTime.now()));
      if (_closed) throw unavailable;
    }
    _next = DateTime.now().add(const Duration(milliseconds: 1100));
    try {
      final bytes = await _request(
        uri,
        maxBytes,
      ).timeout(const Duration(seconds: 20));
      if (!_closed && bytes.length <= 256 * 1024) {
        while (_cache.length >= 40) {
          _cache.remove(_cache.keys.first);
        }
        _cache[uri] = (
          expires: DateTime.now().add(const Duration(minutes: 20)),
          bytes: bytes,
        );
      }
      return bytes;
    } on CatalogFailure {
      rethrow;
    } catch (_) {
      throw unavailable;
    }
  }

  Future<Uint8List> _request(Uri target, int maxBytes) async {
    var uri = target;
    for (var hops = 0; hops < 5; hops++) {
      if (!allowed(uri) || _closed) throw unavailable;
      final request = await _client.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close();
      if (response.isRedirect) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        await response.listen(null).cancel();
        if (next == null) throw unavailable;
        uri = uri.resolve(next);
        continue;
      }
      if (response.statusCode != 200 || response.contentLength > maxBytes) {
        await response.listen(null).cancel();
        if (response.statusCode == 429) {
          _next = DateTime.now().add(const Duration(seconds: 15));
          throw const CatalogFailure(
            'Open Library is busy. Please try again in a minute.',
          );
        }
        throw unavailable;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response) {
        if (part.length + bytes.length > maxBytes || _closed) throw unavailable;
        bytes.add(part);
      }
      return bytes.takeBytes();
    }
    throw unavailable;
  }

  Future<Map<String, dynamic>> _json(
    String path,
    Map<String, String> params,
  ) async {
    final bytes = await _fetch(
      Uri.https('openlibrary.org', path, params),
      2 * 1024 * 1024,
    );
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      throw unavailable;
    }
    throw unavailable;
  }

  Future<Map<String, dynamic>> _search(String title, String author) =>
      _json('/search.json', {
        'title': title.trim(),
        if (author.trim().isNotEmpty) 'author': author.trim(),
        'fields':
            'key,title,author_name,first_publish_year,cover_i,edition_count',
        'limit': '6',
      });

  /// Automatic suggestions need one exact match across a complete result.
  /// The normal search can still show partial or fuzzy results for review.
  Future<CatalogWork?> exact(String title, String author) async {
    if (bookNameKey(title, author) == null ||
        title.length > 512 ||
        author.length > 512) {
      return null;
    }
    final data = await _search(title, author);
    final works = CatalogWork.parse(data);
    if ((data['numFound'] ?? data['num_found']) != works.length ||
        data['numFoundExact'] == false) {
      return null;
    }
    final hits = works.where((work) => work.matches(title, author)).toList();
    return hits.length == 1 ? hits.single : null;
  }

  Future<List<CatalogWork>> search(String title, String author) async {
    if (title.trim().isEmpty) return [];
    final data = await _search(title, author);
    final works = CatalogWork.parse(data);
    return [
      ...works.where((w) => w.matches(title, author)),
      ...works.where((w) => !w.matches(title, author)),
    ];
  }

  Future<List<int>> editions(CatalogWork work) async {
    if (!CatalogWork._key.hasMatch(work.key)) throw unavailable;
    final ids = <int>{if (work.cover != null) work.cover!};
    final record = await _json('${work.key}.json', {});
    final covers = record['covers'];
    if (covers is List) {
      for (final id in covers.map(CatalogWork.coverId).nonNulls) {
        ids.add(id);
        if (ids.length == 9) break;
      }
    }
    if (ids.length >= 2) return ids.toList();
    final data = await _json('${work.key}/editions.json', {'limit': '20'});
    final entries = data['entries'];
    if (entries is! List) throw unavailable;
    for (final entry in entries.whereType<Map>()) {
      final list = entry['covers'];
      if (list is List) {
        for (final id in list.map(CatalogWork.coverId).nonNulls) {
          ids.add(id);
          if (ids.length == 9) return ids.toList();
        }
      }
    }
    return ids.toList();
  }

  Future<Uint8List> image(int id, {bool large = false}) async {
    if (CatalogWork.coverId(id) == null) throw unavailable;
    final uri = Uri.https(
      'covers.openlibrary.org',
      '/b/id/$id-${large ? "L" : "M"}.jpg',
      {'default': 'false'},
    );
    final bytes = await _fetch(uri, large ? 8 * 1024 * 1024 : 1024 * 1024);
    return prepareCover(Stream.value(bytes));
  }
}
