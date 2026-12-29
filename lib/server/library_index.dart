import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../book.dart';
import '../reading_index.dart';
import '../package_bounds.dart';

const _gib = 1024 * 1024 * 1024;
const _compressionMethods = {
  0: CompressionType.none,
  8: CompressionType.deflate,
  12: CompressionType.bzip2,
};
const _entryTypes = {0, 0x4000, 0x8000};
final _summaryControls = RegExp(r'[\x00-\x1f\x7f]');

class UploadConflict implements Exception {
  const UploadConflict();
}

/// Safe capacity causes for the upload API. Keep paths and parser errors private.
enum CatalogLimit implements Exception { books, cache, metadata }

class UploadSpace implements Exception {
  const UploadSpace();
}

// Stage uploads and their cache on the same state filesystem. Leave room
// for progress, pending backups and the other services using this volume.
const uploadReserveBytes = 2 * _gib;

Future<int?> _freeBytes(Directory dir) async {
  if (!Platform.isLinux) return null;
  try {
    final df = await Process.run(
      '/usr/bin/df',
      ['--output=avail', '-B1', '--', dir.path],
      environment: {'LC_ALL': 'C'},
    );
    if (df.exitCode != 0) return null;
    return int.tryParse(df.stdout.toString().trim().split('\n').last.trim());
  } on ProcessException {
    return null;
  }
}

Future<void> reserveUploadSpace(Directory dir, int bytes) async {
  if (!Platform.isLinux) return;
  final free = await _freeBytes(dir);
  if (free == null || free < bytes + uploadReserveBytes) {
    throw const UploadSpace();
  }
}

class ServerIndexLimits {
  final int packageBytes,
      expandedBytes,
      cacheBytes,
      entries,
      packages,
      metadataBytes;
  const ServerIndexLimits({
    this.packageBytes = 64 * _gib,
    this.expandedBytes = 64 * _gib,
    this.cacheBytes = 128 * _gib,
    this.entries = 100000,
    this.packages = 10000,
    // Retained index data only. Each file-backed manifest has its own cap.
    this.metadataBytes = 64 * 1024 * 1024,
  });
}

class IndexedBook {
  final BookFormat format;
  final String id, title, author, revision;
  final String? coverPath;
  final String manifestDigest;
  final List<int> durations;
  final Uint32List blockLengths;
  final int packageBytes, expandedBytes, manifestBytes, catalogBytes;
  final int readingBytes;
  final String? readingDigest;
  File get readingIndex => File(p.join(cache.path, 'reading-index.gz'));
  final File source, package, manifest;
  final Directory cache;
  final FileStat sourceStat;
  final Map<String, int> assets;
  // Only manifest-referenced stored assets may be served from the package.
  final Map<String, int> assetOffsets;
  final int cacheBytes;
  IndexedBook(
    this.id,
    this.title,
    this.author,
    this.coverPath,
    this.revision,
    this.packageBytes,
    this.expandedBytes,
    this.manifestBytes,
    this.catalogBytes,
    this.source,
    this.package,
    this.manifest,
    this.cache,
    this.sourceStat,
    this.assets,
    this.assetOffsets,
    this.cacheBytes,
    this.manifestDigest,
    this.durations,
    this.blockLengths,
    this.readingBytes,
    this.readingDigest,
    this.format,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'revision': revision,
    'sha256': revision,
    if (format != BookFormat.paired) 'format': format.name,
    'packageBytes': packageBytes,
    if (readingDigest != null) ...{
      'indexVersion': 1,
      'indexBytes': readingBytes,
      'indexHash': readingDigest,
    },
    'expandedBytes': expandedBytes,
    if (coverPath != null) 'coverPath': coverPath,
  };
  File asset(String path) => assetOffsets.containsKey(path)
      ? package
      : File(p.joinAll([cache.path, 'content', ...path.split('/')]));
}

class _SourceRecord {
  final FileStat stat;
  final IndexedBook? book;
  final String? warning;
  _SourceRecord(this.stat, this.book, this.warning);
}

/// A read-only, top-level .abook catalog. Immutable file-backed snapshots prevent
/// an in-place source writer from changing bytes under an advertised revision.
class LibraryIndex {
  final Directory sourceDirectory, cacheDirectory;
  final Directory? uploads;
  final ServerIndexLimits limits;
  final Map<String, _SourceRecord> _sources = {};
  final Map<String, IndexedBook> _books = {};
  final Set<String> _knownIds = {};
  final List<String> _warnings = [];
  Future<void>? _refreshing;
  int _cacheBytes = 0;
  Future<int?>? _capacity;
  final _capacityAge = Stopwatch();

  // Only the authenticated, upload-enabled catalog includes this estimate.
  // Coalesce concurrent refreshes. Admission checks always read fresh values.
  Future<Map<String, int>> storage() async {
    if (_capacity == null || _capacityAge.elapsed.inSeconds >= 10) {
      _capacity = _freeBytes(cacheDirectory);
      _capacityAge
        ..reset()
        ..start();
    }
    final free = await _capacity;
    return {
      'cacheBytes': _cacheBytes,
      if (free != null && free >= 0) ...{
        'freeBytes': free,
        'reserveBytes': uploadReserveBytes,
      },
    };
  }

  int _metadataBytes = 0;
  bool _closed = false;
  LibraryIndex(
    this.sourceDirectory,
    this.cacheDirectory, {
    this.limits = const ServerIndexLimits(),
    this.uploads,
  });

  List<IndexedBook> get books => List.unmodifiable(_books.values);
  List<String> get warnings => List.unmodifiable(_warnings);
  IndexedBook? book(String id) => _books[id];
  bool knownId(String id) => _knownIds.contains(id);

  Future<bool> isCurrent(IndexedBook entry) async {
    if (await FileSystemEntity.type(entry.source.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    final canonical = await entry.source.resolveSymbolicLinks();
    return _allowed(canonical) &&
        _sameStat(entry.sourceStat, await entry.source.stat());
  }

  bool _allowed(String canonical) =>
      p.equals(p.dirname(canonical), sourceDirectory.path) ||
      (uploads != null && p.equals(p.dirname(canonical), uploads!.path));

  // Serialize final validation and publication with normal catalog scans.
  // Readers waiting on refresh must not inherit a failed upload's error.
  Future<IndexedBook> publish(
    File partial,
    String digest,
    bool Function() authorized,
  ) async {
    if (_closed || uploads == null) throw StateError('No writable catalog');
    while (_refreshing != null) {
      await _refreshing;
    }
    final result = _publish(partial, digest, authorized);
    _refreshing = result
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _refreshing = null);
    return result;
  }

  Future<IndexedBook> _publish(
    File partial,
    String digest,
    bool Function() authorized,
  ) async {
    await _scan();
    if (_sources.length >= limits.packages || _overflow) {
      throw CatalogLimit.books;
    }
    final target = File(p.join(uploads!.path, '$digest.abook'));
    final entry = await _load(
      partial,
      await partial.stat(),
      publishTo: target,
      expectedDigest: digest,
      authorized: authorized,
    );
    _capacity = null;
    _sources[target.path] = _SourceRecord(entry.sourceStat, entry, null);
    _books[entry.id] = entry;
    _knownIds.add(entry.id);
    return entry;
  }

  bool _overflow = false;

  Future<void> refresh() {
    if (_closed) throw StateError('Library index is closed.');
    return _refreshing ??= _scan().whenComplete(() => _refreshing = null);
  }

  Future<void> _scan() async {
    await cacheDirectory.create(recursive: true);
    final files = <File>[];
    var overflow = false;
    for (final directory in [sourceDirectory, ?uploads]) {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File &&
            p.extension(entity.path).toLowerCase() == '.abook') {
          if (files.length >= limits.packages) {
            overflow = true;
            break;
          }
          files.add(entity);
        }
      }
    }
    _overflow = overflow;
    files.sort((a, b) => a.path.compareTo(b.path));
    _warnings.clear();
    if (overflow) {
      _books.clear();
      _warnings.add(
        'Library exceeds the configured package count limit; no books are published.',
      );
      return; // Never choose an OS-enumeration-dependent subset or miss conflicts.
    }
    final live = files.map((file) => file.path).toSet();
    for (final path in _sources.keys.toList()) {
      if (!live.contains(path)) {
        await _discard(_sources.remove(path)!.book);
      }
    }
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final stat = await file.stat();
      final old = _sources[file.path];
      if (old != null && _sameStat(old.stat, stat)) continue;
      await _discard(old?.book);
      try {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            !_allowed(await file.resolveSymbolicLinks())) {
          throw const FormatException('Source is not a regular library file.');
        }
        final entry = await _load(file, stat);
        _sources[file.path] = _SourceRecord(stat, entry, null);
        _knownIds.add(entry.id);
        if (_knownIds.length > limits.packages * 2) {
          _knownIds.remove(_knownIds.first);
        }
      } catch (_) {
        // No archive paths, local source paths or parser details cross the wire.
        _sources[file.path] = _SourceRecord(
          stat,
          null,
          'Package ${i + 1} is invalid, changed while indexing, or exceeds server limits.',
        );
      }
    }
    _books.clear();
    final conflicts = <String>{};
    for (final source in _sources.values) {
      if (source.warning != null) _warnings.add(source.warning!);
      final entry = source.book;
      if (entry == null || conflicts.contains(entry.id)) continue;
      final previous = _books[entry.id];
      if (previous != null && previous.revision != entry.revision) {
        _books.remove(entry.id);
        conflicts.add(entry.id);
        _warnings.add(
          'Conflicting packages use book ID ${entry.id}; none is published.',
        );
      } else {
        _books[entry.id] = entry;
      }
    }
  }

  Future<IndexedBook> _load(
    File source,
    FileStat stat, {
    File? publishTo,
    String? expectedDigest,
    bool Function()? authorized,
  }) async {
    if (stat.size <= 0 || stat.size > limits.packageBytes) {
      throw const FormatException('Package exceeds size limits.');
    }
    // Private, content-addressed uploads have a single writer and are never
    // replaced in place. User-managed books still require a stable snapshot.
    final privateFile =
        uploads != null && p.equals(p.dirname(source.path), uploads!.path);
    final digestName = RegExp(r'^[0-9a-f]{64}\.abook$')
        .hasMatch(p.basename(source.path));
    final managed = privateFile && (publishTo != null || digestName);
    var cacheBytes = managed ? 0 : stat.size;
    if (_cacheBytes + cacheBytes > limits.cacheBytes) throw CatalogLimit.cache;
    final cache = await cacheDirectory.createTemp('book-');
    final snapshot = managed
        ? source
        : File(p.join(cache.path, 'package.abook'));
    InputFileStream? input;
    var retained = false;
    var expanded = 0;
    var manifestBytes = 0;
    try {
      // Copy/hash with bounded streams, never readAsBytes on package or media.
      if (!managed) {
        final sink = snapshot.openWrite();
        try {
          await sink.addStream(source.openRead(0, stat.size));
          await sink.flush();
        } finally {
          await sink.close();
        }
      }
      if (await snapshot.length() != stat.size ||
          !_sameStat(stat, await source.stat())) {
        throw const FormatException('Source changed during indexing.');
      }
      final revision = (await sha256.bind(snapshot.openRead()).first)
          .toString();
      if ((expectedDigest != null && revision != expectedDigest) ||
          (managed &&
              publishTo == null &&
              p.basename(source.path) != '$revision.abook')) {
        throw const FormatException('Upload checksum mismatch');
      }
      final offsets = await boundPackageDirectory(snapshot);
      final stored = <String, ({int offset, int length})>{};
      input = InputFileStream(snapshot.path);
      final directory = ZipDirectory()..read(input);
      if (directory.fileHeaders.isEmpty ||
          directory.fileHeaders.length > limits.entries ||
          directory.fileHeaders.length !=
              directory.totalCentralDirectoryEntries ||
          directory.numberOfThisDisk != 0 ||
          directory.diskWithTheStartOfTheCentralDirectory != 0) {
        throw const FormatException('Invalid package directory.');
      }
      final names = <String, bool>{};
      for (final header in directory.fileHeaders) {
        final zip = header.file!;
        final isDirectory = zip.filename.endsWith('/');
        final name = isDirectory
            ? zip.filename.substring(0, zip.filename.length - 1)
            : zip.filename;
        safeBookPath(name);
        if (name.length > 1024) {
          throw const FormatException('Package path is too long.');
        }
        if (name == 'book.json') {
          manifestBytes = zip.uncompressedSize;
        }
        // ZIP Zstandard can advertise an attacker-controlled decoder window.
        // Personal .abook packages use stored/deflate; bzip2 has a bounded block.
        if (!_compressionMethods.containsKey(header.compressionMethod) ||
            zip.compressionMethod !=
                _compressionMethods[header.compressionMethod]) {
          throw const FormatException('Unsupported package compression.');
        }
        if (header.filename != zip.filename ||
            header.uncompressedSize != zip.uncompressedSize ||
            header.compressedSize != zip.compressedSize ||
            header.crc32 != zip.crc32 ||
            header.diskNumberStart != 0 ||
            (header.generalPurposeBitFlag & 1) != 0) {
          throw const FormatException('Inconsistent package headers.');
        }
        if (isDirectory && zip.uncompressedSize != 0) {
          throw const FormatException('Directory contains file data.');
        }
        if (name.split('/').any((part) => part == '.' || part == '..') ||
            !_entryTypes.contains(
              (header.externalFileAttributes >> 16) & 0xf000,
            ) ||
            (zip.flags & 1) != 0 ||
            names.containsKey(name.toLowerCase()) ||
            name.toLowerCase() == 'progress.json' ||
            name.toLowerCase() == 'progress.json.tmp') {
          throw const FormatException('Unsafe package entry.');
        }
        names[name.toLowerCase()] = isDirectory;
        expanded += zip.uncompressedSize;
        if (zip.uncompressedSize < 0 ||
            expanded > limits.expandedBytes ||
            (name == 'book.json' && zip.uncompressedSize > 64 * 1024 * 1024)) {
          throw const FormatException('Expanded package exceeds limits.');
        }
        final offset = offsets[header.localHeaderOffset];
        if (!isDirectory && name != 'book.json' && offset != null) {
          if (header.compressionMethod != 0 ||
              zip.uncompressedSize != zip.compressedSize ||
              offset > stat.size - zip.uncompressedSize) {
            throw const FormatException('Inconsistent stored entry.');
          }
          stored[name] = (offset: offset, length: zip.uncompressedSize);
        } else {
          cacheBytes += zip.uncompressedSize;
        }
        if (_cacheBytes + cacheBytes > limits.cacheBytes) {
          throw CatalogLimit.cache;
        }
      }
      if (manifestBytes <= 0 || names['book.json'] != false) {
        throw const FormatException(
          'Package requires a regular book.json manifest.',
        );
      }
      for (final name in names.keys) {
        final parts = name.split('/');
        for (var i = 1; i < parts.length; i++) {
          if (names[parts.take(i).join('/')] == false) {
            throw const FormatException('File is also an archive directory.');
          }
        }
      }
      if (publishTo != null) await reserveUploadSpace(uploads!, cacheBytes);
      final content = await Directory(p.join(cache.path, 'content')).create();
      for (final header in directory.fileHeaders) {
        final zip = header.file!;
        if (zip.filename.endsWith('/')) continue;
        final span = stored[zip.filename];
        if (span != null) {
          // Check the exact bytes that HTTP will serve, including unreferenced
          // entries in the archive. Never allocate a whole audio track.
          final raw = input.subset(position: span.offset, length: span.length);
          var crc = 0;
          var remaining = span.length;
          while (remaining > 0) {
            final bytes = raw
                .readBytes(remaining > 65536 ? 65536 : remaining)
                .toUint8List();
            if (bytes.isEmpty) {
              throw const FormatException('Short stored entry.');
            }
            crc = getCrc32(bytes, crc);
            remaining -= bytes.length;
          }
          if (crc != zip.crc32) {
            throw const FormatException('Invalid stored checksum.');
          }
          continue;
        }
        final target = File(
          p.joinAll([content.path, ...zip.filename.split('/')]),
        );
        await target.parent.create(recursive: true);
        final output = _CheckedOutput(target.path, zip.uncompressedSize);
        try {
          zip.decompress(output);
          if (output.length != zip.uncompressedSize ||
              output.crc != zip.crc32) {
            throw const FormatException('Invalid package checksum or size.');
          }
        } finally {
          output.closeSync();
        }
      }
      input.closeSync();
      input = null;
      final book = await ReaderBook.load(content.path);
      if (book.title.trim().isEmpty ||
          book.title.length > 4096 ||
          book.author.length > 4096 ||
          _summaryControls.hasMatch(book.title) ||
          _summaryControls.hasMatch(book.author)) {
        throw const FormatException('Book summary exceeds limits.');
      }
      String? coverPath;
      for (final block in book.blocks) {
        if (block.image != null) {
          coverPath = block.image;
          break;
        }
      }
      final assets = <String>{
        ...book.tracks.map((track) => track.path),
        ...book.blocks
            .where((block) => block.image != null)
            .map((block) => block.image!),
      };
      // book.json, cues and text are not kept in IndexedBook. They are
      // already charged to the disk cache. Account for the compact catalog
      // instead, with allowances for object/map overhead and UTF-16 strings.
      final catalogBytes =
          1024 +
          2 *
              (book.id.length +
                  book.title.length +
                  book.author.length +
                  (publishTo ?? source).path.length) +
          book.blocks.length * Uint32List.bytesPerElement +
          book.tracks.length * 8 +
          assets.fold<int>(
            0,
            (bytes, path) =>
                bytes +
                128 +
                (stored.containsKey(path) ? 64 : 0) +
                2 * path.length,
          );
      if (_metadataBytes + catalogBytes > limits.metadataBytes) {
        throw CatalogLimit.metadata;
      }
      final assetBytes = <String, int>{};
      final assetOffsets = <String, int>{};
      for (final asset in assets) {
        final span = stored[asset];
        if (span != null) {
          assetBytes[asset] = span.length;
          assetOffsets[asset] = span.offset;
          continue;
        }
        final assetStat = await File(book.resolve(asset)).stat();
        if (asset == 'book.json' ||
            asset.split('/').any((s) => s == '.' || s == '..') ||
            assetStat.type != FileSystemEntityType.file) {
          throw const FormatException('Missing or invalid referenced media.');
        }
        assetBytes[asset] = assetStat.size;
      }
      if (!_sameStat(stat, await source.stat()) ||
          await FileSystemEntity.type(source.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const FormatException('Source changed during indexing.');
      }
      final manifestFile = File(p.join(content.path, 'book.json'));
      final digest = await sha256.bind(manifestFile.openRead()).first;
      // The index is optional. A full snapshot still works at the cache limit.
      var indexBytes = 0;
      String? indexHash;
      final packed = ReadingIndex.encode(book);
      if (packed != null &&
          _cacheBytes + cacheBytes + packed.length <= limits.cacheBytes) {
        if (publishTo != null) {
          await reserveUploadSpace(uploads!, packed.length);
        }
        await File(p.join(cache.path, 'reading-index.gz')).writeAsBytes(packed);
        indexBytes = packed.length;
        indexHash = sha256.convert(packed).toString();
      }
      if (publishTo != null) {
        if (_sources.values.any((s) => s.book?.id == book.id) ||
            await FileSystemEntity.type(publishTo.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          throw const UploadConflict();
        }
        if (!authorized!()) throw const UploadConflict();
        // Only this service owns the private upload directory. Files appear
        // under their final name only after all manifest and CRC checks pass.
        source = await source.rename(publishTo.path);
        stat = await source.stat();
      }
      cacheBytes += indexBytes;
      _cacheBytes += cacheBytes;
      _metadataBytes += catalogBytes;
      retained = true;
      return IndexedBook(
        book.id,
        book.title,
        book.author,
        coverPath,
        revision,
        stat.size,
        expanded,
        manifestBytes,
        catalogBytes,
        source,
        managed ? source : snapshot,
        manifestFile,
        cache,
        stat,
        Map.unmodifiable(assetBytes),
        Map.unmodifiable(assetOffsets),
        cacheBytes,
        digest.toString(),
        List.unmodifiable(book.tracks.map((t) => t.durationMs)),
        Uint32List.fromList(book.blocks.map((b) => b.text.length).toList()),
        indexBytes,
        indexHash,
        book.format,
      );
    } finally {
      input?.closeSync();
      if (!retained && await cache.exists()) {
        await cache.delete(recursive: true);
      }
    }
  }

  Future<void> _discard(IndexedBook? entry) async {
    if (entry == null) return;
    _metadataBytes -= entry.catalogBytes;
    try {
      await entry.cache.delete(recursive: true);
      _cacheBytes -= entry.cacheBytes;
    } on FileSystemException {
      // An open Windows response may retain a snapshot until stop. Its bytes
      // remain charged to the budget; never delete outside our owned cache.
    }
  }

  Future<void> close() async {
    _closed = true;
    await _refreshing;
    if (await cacheDirectory.exists()) {
      await cacheDirectory.delete(recursive: true);
    }
  }
}

bool _sameStat(FileStat a, FileStat b) =>
    a.type == b.type &&
    a.size == b.size &&
    a.modified == b.modified &&
    a.changed == b.changed;

class _CheckedOutput extends OutputStream {
  final OutputFileStream _output;
  final int maximum;
  int _crc = 0xffffffff;
  int get crc => _crc ^ 0xffffffff;
  _CheckedOutput(String path, this.maximum)
    : _output = OutputFileStream(path),
      super(byteOrder: ByteOrder.littleEndian);
  @override
  int get length => _output.length;
  void _bound(int count) {
    if (count < 0 || length + count > maximum) {
      throw const FormatException('Decoded entry exceeds advertised size.');
    }
  }

  @override
  void writeByte(int value) {
    _bound(1);
    _crc = getCrc32Byte(_crc, value);
    _output.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _bound(count);
    if (count == bytes.length) {
      _crc = getCrc32(bytes, crc) ^ 0xffffffff;
    } else {
      for (var i = 0; i < count; i++) {
        _crc = getCrc32Byte(_crc, bytes[i]);
      }
    }
    _output.writeBytes(bytes, length: count);
  }

  @override
  void writeStream(InputStream stream) {
    while (!stream.isEOS) {
      final bytes = stream.readBytes(65536).toUint8List();
      if (bytes.isEmpty) break;
      writeBytes(bytes);
    }
  }

  @override
  Uint8List subset(int start, [int? end]) => _output.subset(start, end);
  @override
  void clear() => throw UnsupportedError('Cannot clear validated output.');
  @override
  void flush() => _output.flush();
  @override
  void closeSync() => _output.closeSync();
}
