import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'book_details.dart';
import 'library.dart';
import 'reading_sync.dart';
import 'remote_media.dart';

String _digest(List<String> parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts))).toString();
String editionKey(String id, String manifest) => _digest([id, manifest]);

/// One private record per edition. Server versions are local receipts and
/// never leave this device in a reading backup.
class ShelfRecord {
  final BookDetails value;
  final int version;
  final String? binding;
  final bool pending;
  const ShelfRecord({
    this.value = const BookDetails(),
    this.version = 0,
    this.binding,
    this.pending = false,
  });
  ShelfRecord edit(BookDetails next) => ShelfRecord(
    value: next,
    version: version,
    binding: binding,
    pending: true,
  );
  Map<String, dynamic> toJson() => {
    'version': version,
    'value': value.toJson(),
    if (binding != null) 'binding': binding,
    'pending': pending,
  };
}

class DetailsStore {
  DetailsStore(BookLibrary library)
    : directory = Directory(
        p.join(library.root.parent.path, 'library-details'),
      );
  final Directory directory;
  static final _key = RegExp(r'^[0-9a-f]{64}$');
  File _file(String key) {
    if (!_key.hasMatch(key)) throw const FormatException('Invalid edition.');
    return File(p.join(directory.path, '$key.json'));
  }

  Future<ShelfRecord> read(String key) async {
    final file = _file(key);
    if (!await file.exists()) return const ShelfRecord();
    if (await file.length() > BookDetails.maxBytes) {
      throw const FormatException('Invalid book details.');
    }
    final raw = jsonDecode(await file.readAsString());
    final details = EditionDetails.parse(raw);
    final binding = raw['binding'];
    if (binding != null && (binding is! String || !_key.hasMatch(binding))) {
      throw const FormatException('Invalid edition.');
    }
    return ShelfRecord(
      value: details.value,
      version: details.version,
      binding: binding as String?,
      pending: raw['pending'] == true,
    );
  }

  Future<void> write(String key, ShelfRecord data) async {
    final target = _file(key);
    final raw = utf8.encode(jsonEncode(data));
    if (raw.length > BookDetails.maxBytes) {
      throw const FormatException('Book details too large.');
    }
    await directory.create(recursive: true);
    final tmp = File('${target.path}.${remoteNonce()}.tmp');
    try {
      await tmp.writeAsBytes(raw, flush: true);
      await tmp.rename(target.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<Map<String, BookDetails>> capture(int maxBytes) async {
    final entries = <String, BookDetails>{};
    if (!await directory.exists()) return entries;
    var size = 0;
    await for (final file in directory.list(followLinks: false)) {
      final key = p.basenameWithoutExtension(file.path);
      if (file is! File ||
          p.extension(file.path) != '.json' ||
          !_key.hasMatch(key)) {
        continue;
      }
      size += await file.length();
      if (size > maxBytes) {
        throw const FormatException('Reading backup is too large.');
      }
      entries[key] = (await read(key)).value;
    }
    return entries;
  }

  static String binding(SyncSource source) =>
      _digest([source.server.serverId, source.entry.revision]);

  // Only exchange changed editions. No cover bytes travel in a catalog.
  Future<({ShelfRecord record, EditionDetails? conflict})> sync(
    String key,
    ShelfRecord current,
    SyncSource source, {
    required bool Function() active,
  }) async {
    final advertised = source.entry.detailsVersion;
    final server = binding(source);
    final unchanged = (record: current, conflict: null as EditionDetails?);
    if (advertised == null || !active()) return unchanged;
    // An older server would discard the link when echoing an edit.
    if (!source.entry.editionLinks && current.value.editionGroup != null) {
      return unchanged;
    }
    if (current.binding != null && current.binding != server) return unchanged;
    if (!current.pending && current.version == advertised) return unchanged;
    final http = RemoteTransport.client();
    try {
      final response = await RemoteTransport.json(
        http,
        source.server,
        ['v1', 'books', source.entry.id, source.entry.revision, 'details'],
        body: current.pending
            ? {
                ...EditionDetails(current.version, current.value).toJson(),
                if (source.entry.editionLinks) 'editionLinks': 1,
              }
            : null,
        maximumBytes: BookDetails.maxBytes,
      ).timeout(const Duration(seconds: 12));
      if (!active()) return unchanged;
      final remote = EditionDetails.parse(response);
      if (current.pending &&
              (response['accepted'] != true ||
                  !remote.value.same(current.value)) ||
          remote.version < current.version) {
        return (record: current, conflict: remote);
      }
      final next = ShelfRecord(
        value: remote.value,
        version: remote.version,
        binding: server,
      );
      await write(key, next);
      return (record: next, conflict: null);
    } finally {
      http.close(force: true);
    }
  }
}
