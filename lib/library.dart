import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart' show PlatformFile;
import 'package:flutter/services.dart';

import 'book.dart';
import 'download_info.dart';
import 'package_bounds.dart';

const importReserveBytes = 64 * 1024 * 1024;

class BookLibrary {
  final Directory root;
  final List<String> warnings = [];
  final Future<int> Function()? freeSpaceProvider;
  Future<void> _saving = Future.value();
  Future<void> _importing = Future.value();
  BookLibrary(this.root, {this.freeSpaceProvider});
  static const _storage = MethodChannel('audiosubs_reader/remote_storage');

  Future<bool> suitableForDownload() async {
    if (!Platform.isAndroid) return Platform.isWindows;
    try {
      return await _storage.invokeMethod<bool>('wifi') == true;
    } catch (_) {
      return false;
    }
  }

  Future<int> _nativeFreeBytes() async {
    final result = await _storage.invokeMethod<int>('freeBytes', {
      'path': root.path,
    });
    if (result == null) {
      throw const FileSystemException('Cannot check available storage.');
    }
    return result;
  }

  static Future<BookLibrary> open() async {
    final support = await getApplicationSupportDirectory();
    final root = Directory(p.join(support.path, 'books'));
    await root.create(recursive: true);
    final library = BookLibrary(root);
    await library.recoverImports();
    return library;
  }

  Future<int> freeBytes() async {
    final available = await (freeSpaceProvider?.call() ?? _nativeFreeBytes());
    if (available < 0) {
      throw const FileSystemException('Cannot check available storage.');
    }
    return available;
  }

  Future<List<ReaderBook>> books() async {
    final result = <ReaderBook>[];
    warnings.clear();
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory || p.basename(entry.path).startsWith('.')) {
        continue;
      }
      try {
        result.add(await Isolate.run(() => ReaderBook.load(entry.path)));
      } catch (error) {
        warnings.add('${p.basename(entry.path)}: $error');
      }
    }
    result.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
    return result;
  }

  /// Startup only: never remove another in-flight import's staging directory.
  Future<void> recoverImports() async {
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Directory && p.basename(entry.path).startsWith('.import-')) {
        await entry.delete(recursive: true);
      }
    }
  }

  Future<ReaderBook> importPackage(
    String path, {
    String? expectedBookId,
    String? downloadKey,
    int? maximumExpandedBytes,
    bool Function()? isCancelled,
    Future<void> Function()? beforeCommit,
  }) {
    final operation = _importing.then(
      (_) => _importWithSpaceCheck(
        path,
        expectedBookId,
        downloadKey,
        maximumExpandedBytes,
        isCancelled,
        beforeCommit,
      ),
    );
    _importing = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<ReaderBook> _importWithSpaceCheck(
    String path,
    String? expectedBookId,
    String? downloadKey,
    int? maximumExpandedBytes,
    bool Function()? isCancelled,
    Future<void> Function()? beforeCommit,
  ) async {
    if (Uri.tryParse(path)?.scheme == 'content') {
      throw const FormatException(
        'Choose this document through the system picker.',
      );
    }
    final requests = ReceivePort();
    Timer? cancellationTimer;
    final worker = Isolate.run(
      _PackageImportJob(
        path,
        root.path,
        requests.sendPort,
        expectedBookId,
        downloadKey,
        maximumExpandedBytes,
      ).run,
    );
    final checking = () async {
      await for (final message in requests) {
        final values = message as List;
        final response = values[1] as SendPort;
        try {
          if (values[0] is String) {
            if (isCancelled != null) {
              final marker = File(values[0] as String);
              cancellationTimer = Timer.periodic(
                const Duration(milliseconds: 100),
                (_) {
                  try {
                    if (isCancelled() && !marker.existsSync()) {
                      marker.writeAsStringSync('');
                    }
                  } catch (_) {
                    // The final worker boundary still refuses publication.
                  }
                },
              );
            }
            response.send(
              isCancelled?.call() == true ? 'Book import cancelled.' : null,
            );
          } else if (isCancelled?.call() == true) {
            response.send('Book import cancelled.');
          } else if (values[0] == -1) {
            if (beforeCommit != null) {
              try {
                await beforeCommit();
              } catch (error) {
                response.send(error.toString());
                continue;
              }
            }
            cancellationTimer?.cancel();
            response.send(
              isCancelled?.call() == true ? 'Book import cancelled.' : null,
            );
          } else if (values[0] != null &&
              await freeBytes() < (values[0] as int) + importReserveBytes) {
            response.send(
              'Not enough storage to extract this book. Free space for the expanded book plus 64 MiB is required.',
            );
          } else {
            response.send(null);
          }
        } catch (_) {
          response.send('Cannot check available storage.');
        }
      }
    }();
    try {
      return await worker;
    } finally {
      cancellationTimer?.cancel();
      requests.close();
      await checking;
    }
  }

  Future<ReaderBook> importPickedPackage(PlatformFile selected) async {
    final path = selected.path;
    if (path != null) return importPackage(path);
    // Provider content is streamed, never treated as a filesystem URI or
    // buffered in audiobook-sized memory.
    final cache = await getTemporaryDirectory();
    final staging = await cache.createTemp('reading-book-');
    try {
      final file = File(p.join(staging.path, 'import.abook'));
      await selected.readAsByteStream().cast<List<int>>().pipe(
        file.openWrite(),
      );
      return await importPackage(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<String?> mostRecent(List<ReaderBook> books) =>
      mostRecentId(books.map((book) => book.id));

  /// For a large library most IDs have no saved state. Take one directory
  /// snapshot per refresh instead of probing the disk for each missing file.
  /// A failed listing falls back to the ordinary per-book checks.
  static Future<Set<String>?> recordNames(Directory folder) async {
    try {
      final keys = <String>{};
      if (!await folder.exists()) return keys;
      await for (final entry in folder.list(followLinks: false)) {
        final name = p.basename(entry.path).toLowerCase();
        if (name.endsWith('.json')) {
          keys.add(name.substring(0, name.length - 5));
        }
      }
      return keys;
    } on FileSystemException {
      return null;
    }
  }

  Future<Set<String>?> _progressNames() =>
      recordNames(Directory(p.join(root.parent.path, 'progress')));

  /// Include legacy local book folders so streamed books can still migrate
  /// their old progress. Never cache this listing across refreshes.
  Future<Set<String>?> positionCandidates() => _progressOperation(() async {
    final keys = await _progressNames();
    if (keys == null) return null;
    try {
      if (await root.exists()) {
        await for (final entry in root.list(followLinks: false)) {
          keys.add(p.basename(entry.path).toLowerCase());
        }
      }
      return keys;
    } on FileSystemException {
      return null;
    }
  });

  Future<String?> mostRecentId(Iterable<String> ids) async {
    String? id;
    DateTime? latest;
    final books = ids.toList(growable: false);
    final keys = books.length >= 128 ? await _progressNames() : null;
    for (final bookId in books) {
      final file = _progressFile(bookId);
      if (keys != null && !keys.contains(bookId.toLowerCase())) continue;
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file &&
          (latest == null || stat.modified.isAfter(latest))) {
        latest = stat.modified;
        id = bookId;
      }
    }
    return id;
  }

  File _progressFile(String id) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id)) {
      throw const FormatException('Invalid book ID.');
    }
    safeBookPath(id);
    return File(p.join(root.parent.path, 'progress', '$id.json'));
  }

  Future<File> _migrateProgress(String id, {String? directory}) async {
    final destination = _progressFile(id);
    if (await destination.exists()) return destination;
    // The canonical local folder is checked even for streamed metadata.
    final candidates = {
      p.join(root.path, id, 'progress.json'),
      if (directory != null) p.join(directory, 'progress.json'),
    };
    for (final path in candidates) {
      final legacy = File(path);
      if (!await legacy.exists()) continue;
      final content = await legacy.readAsString();
      ReadingProgress.fromJson(jsonDecode(content) as Map<String, dynamic>);
      await destination.parent.create(recursive: true);
      final temporary = File('${destination.path}.tmp');
      await temporary.writeAsString(content, flush: true);
      await temporary.rename(destination.path);
      await legacy.delete();
      break;
    }
    return destination;
  }

  Future<T> _progressOperation<T>(Future<T> Function() action) {
    final operation = _saving.then((_) => action());
    _saving = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<ReadingProgress> savedPosition(String id) =>
      _progressOperation(() async {
        final file = await _migrateProgress(id);
        if (!await file.exists()) return const ReadingProgress();
        return ReadingProgress.fromJson(
          jsonDecode(await file.readAsString()) as Map<String, dynamic>,
        );
      });

  Future<ReadingProgress> progress(ReaderBook book) =>
      _progressOperation(() async {
        final file = await _migrateProgress(book.id, directory: book.directory);
        if (!await file.exists()) return const ReadingProgress();
        final value = ReadingProgress.fromJson(
          jsonDecode(await file.readAsString()) as Map<String, dynamic>,
        );
        if (value.track >= book.tracks.length) {
          throw const FormatException('Saved audio track is missing.');
        }
        return value;
      });

  Future<void> saveProgress(ReaderBook book, ReadingProgress progress) =>
      savePosition(book.id, progress, directory: book.directory);

  /// Progress is keyed by book ID, including streamed and currently removed books.
  Future<void> savePosition(
    String id,
    ReadingProgress progress, {
    String? directory,
  }) => _progressOperation(() async {
    final file = await _migrateProgress(id, directory: directory);
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(progress.toJson()), flush: true);
    await temporary.rename(file.path);
  });

  Future<Map<String, ReadingProgress>> savedPositions() =>
      _progressOperation(() async {
        final result = <String, ReadingProgress>{};
        final folder = Directory(p.join(root.parent.path, 'progress'));
        if (!await folder.exists()) return result;
        await for (final entry in folder.list(followLinks: false)) {
          if (entry is! File || p.extension(entry.path) != '.json') continue;
          final id = p.basenameWithoutExtension(entry.path);
          _progressFile(id);
          if (await entry.length() > 4096) {
            throw const FormatException('Invalid position file.');
          }
          result[id] = ReadingProgress.fromJson(
            jsonDecode(await entry.readAsString()) as Map<String, dynamic>,
          );
        }
        return result;
      });

  Future<bool> removeVerifiedDownload(
    String id,
    String key,
    bool Function() idle,
  ) => _progressOperation(() async {
    _progressFile(id);
    final folder = Directory(p.join(root.path, id));
    if (!idle() || !await DownloadInfo.matches(folder, key) || !idle()) {
      return false;
    }
    // Device progress and annotations live outside this directory. Older
    // folders without a matching receipt never reach this point.
    await folder.delete(recursive: true);
    return true;
  });

  /// Remove only the local copy, preserving source-independent playback state.
  Future<void> removeBook(String id) => _progressOperation(() async {
    await _migrateProgress(id);
    final directory = Directory(p.join(root.path, id));
    if (await FileSystemEntity.type(directory.path, followLinks: false) ==
        FileSystemEntityType.directory) {
      await directory.delete(recursive: true);
    }
  });
}

class _PackageImportJob {
  final String source, root;
  final SendPort requests;
  final String? expectedBookId, downloadKey;
  final int? maximumExpandedBytes;
  const _PackageImportJob(
    this.source,
    this.root,
    this.requests,
    this.expectedBookId,
    this.downloadKey,
    this.maximumExpandedBytes,
  );
  Future<ReaderBook> run() => _importPackage(
    source,
    root,
    requests,
    expectedBookId,
    downloadKey,
    maximumExpandedBytes,
  );
}

Future<void> _importBoundary(SendPort requests, [Object? expandedBytes]) async {
  final response = ReceivePort();
  try {
    requests.send([expandedBytes, response.sendPort]);
    final error = await response.first;
    if (error != null) throw FileSystemException(error as String);
  } finally {
    response.close();
  }
}

Future<ReaderBook> _importPackage(
  String source,
  String root,
  SendPort requests,
  String? expectedBookId,
  String? downloadKey,
  int? maximumExpandedBytes,
) async {
  final staging = await Directory(root).createTemp('.import-');
  InputFileStream? input;
  try {
    final cancellation = File(p.join(staging.path, '.device-import-cancel'));
    await _importBoundary(requests, cancellation.path);
    await boundPackageDirectory(File(source));
    input = InputFileStream(source);
    final directory = ZipDirectory()..read(input);
    if (directory.fileHeaders.isEmpty ||
        directory.fileHeaders.length > 100000 ||
        directory.fileHeaders.length !=
            directory.totalCentralDirectoryEntries ||
        directory.numberOfThisDisk != 0 ||
        directory.diskWithTheStartOfTheCentralDirectory != 0) {
      throw const FormatException('Invalid package directory.');
    }
    final names = <String, bool>{};
    var total = 0;
    for (final header in directory.fileHeaders) {
      final zip = header.file!;
      if (zip.filename != header.filename ||
          zip.uncompressedSize != header.uncompressedSize ||
          zip.compressedSize != header.compressedSize ||
          zip.crc32 != header.crc32 ||
          zip.flags != header.generalPurposeBitFlag) {
        throw const FormatException('Package ZIP headers disagree.');
      }
      final isDirectory = zip.filename.endsWith('/');
      final name = isDirectory
          ? zip.filename.substring(0, zip.filename.length - 1)
          : zip.filename;
      safeBookPath(name);
      final kind = (header.externalFileAttributes >> 16) & 0xf000;
      if ((kind != 0 && kind != 0x8000 && kind != 0x4000) ||
          (zip.flags & 1) != 0 ||
          names.containsKey(name.toLowerCase()) ||
          (isDirectory && zip.uncompressedSize != 0)) {
        throw const FormatException(
          'Package contains links, encryption or duplicate paths.',
        );
      }
      if ((header.compressionMethod != 0 &&
              header.compressionMethod != 8 &&
              header.compressionMethod != 12) ||
          (zip.compressionMethod != CompressionType.none &&
              zip.compressionMethod != CompressionType.deflate &&
              zip.compressionMethod != CompressionType.bzip2)) {
        throw const FormatException('Unsupported package compression.');
      }
      names[name.toLowerCase()] = isDirectory;
      total += zip.uncompressedSize;
      if (zip.uncompressedSize < 0 || total > 64 * 1024 * 1024 * 1024) {
        throw const FormatException('Expanded package exceeds 64 GiB.');
      }
      if (name == 'book.json' && zip.uncompressedSize > 64 * 1024 * 1024) {
        throw const FormatException('Book manifest exceeds 64 MiB.');
      }
      if (name.toLowerCase().split('/').first == DownloadInfo.marker ||
          name.toLowerCase() == 'progress.json' ||
          name.toLowerCase() == 'progress.json.tmp' ||
          name.toLowerCase() == '.device-import-cancel' ||
          name.toLowerCase().startsWith('.device-import-cancel/')) {
        throw const FormatException(
          'Package must not contain device playback state.',
        );
      }
    }
    for (final name in names.keys) {
      final parts = name.split('/');
      for (var index = 1; index < parts.length; index++) {
        if (names[parts.take(index).join('/')] == false) {
          throw const FormatException('Package file is also a directory.');
        }
      }
    }
    if (maximumExpandedBytes != null && total > maximumExpandedBytes) {
      throw const FormatException(
        'Package expanded size does not match its catalog.',
      );
    }
    await _importBoundary(requests, total);
    for (final header in directory.fileHeaders) {
      final zip = header.file!;
      if (zip.filename.endsWith('/')) continue;
      await _importBoundary(requests);
      final target = File(
        p.joinAll([staging.path, ...zip.filename.split('/')]),
      );
      await target.parent.create(recursive: true);
      unpackChecked(zip, target, cancellation);
    }
    final book = await ReaderBook.load(staging.path);
    if (expectedBookId != null && book.id != expectedBookId) {
      throw const FormatException(
        'Package book ID does not match its catalog.',
      );
    }
    for (final relative in {
      ...book.tracks.map((track) => track.path),
      ...book.blocks
          .where((block) => block.image != null)
          .map((block) => block.image!),
    }) {
      if (!await File(book.resolve(relative)).exists()) {
        throw FormatException('Package is missing $relative.');
      }
    }
    final destination = Directory(p.join(root, book.id));
    if (await destination.exists()) {
      final saved = await ReaderBook.load(destination.path);
      // A matching ID alone cannot establish that the existing text and
      // recordings are the ones the user selected. Never overwrite either.
      for (final relative in {
        'book.json',
        ...book.tracks.map((t) => t.path),
        ...book.blocks.map((b) => b.image).nonNulls,
      }) {
        await _importBoundary(requests);
        final a = File(book.resolve(relative)),
            b = File(saved.resolve(relative));
        if (!await b.exists() ||
            await a.length() != await b.length() ||
            await sha256.bind(a.openRead()).first !=
                await sha256.bind(b.openRead()).first) {
          throw const FormatException(
            'A different edition already uses this book ID. Your existing copy is unchanged. Prepare the new edition with a different ID.',
          );
        }
      }
      await _importBoundary(requests, -1);
      return saved;
    }
    await _importBoundary(requests, -1);
    if (await cancellation.exists()) {
      throw const FileSystemException('Book import cancelled.');
    }
    if (downloadKey != null) {
      await DownloadInfo.stamp(staging, downloadKey);
    }
    if (await cancellation.exists()) {
      throw const FileSystemException('Book import cancelled.');
    }
    await staging.rename(destination.path);
    return await ReaderBook.load(destination.path);
  } on ArchiveException {
    throw const FormatException('Invalid or truncated package archive.');
  } on RangeError {
    throw const FormatException('Invalid or truncated package archive.');
  } finally {
    input?.closeSync();
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

class _PackageOutput extends OutputStream {
  final OutputFileStream _output;
  final int maximum;
  final File cancellation;
  int _rawCrc = 0xffffffff;
  int _untilCancellationCheck = 0;

  _PackageOutput(String path, this.maximum, this.cancellation)
    : _output = OutputFileStream(path),
      super(byteOrder: ByteOrder.littleEndian);

  int get crc => _rawCrc ^ 0xffffffff;
  @override
  int get length => _output.length;

  void _bound(int count) {
    if (count < 0 || length + count > maximum) {
      throw const FormatException(
        'Decoded package entry exceeds its advertised size.',
      );
    }
    _untilCancellationCheck -= count;
    if (_untilCancellationCheck <= 0) {
      _untilCancellationCheck = 65536;
      if (cancellation.existsSync()) {
        throw const FileSystemException('Book import cancelled.');
      }
    }
  }

  @override
  void writeByte(int value) {
    _bound(1);
    _rawCrc = getCrc32Byte(_rawCrc, value);
    _output.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _bound(count);
    if (count > bytes.length) {
      throw const FormatException('Invalid decoded chunk.');
    }
    if (count == bytes.length) {
      _rawCrc = getCrc32(bytes, _rawCrc ^ 0xffffffff) ^ 0xffffffff;
    } else {
      for (var index = 0; index < count; index++) {
        _rawCrc = getCrc32Byte(_rawCrc, bytes[index]);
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
  void clear() =>
      throw UnsupportedError('Cannot clear validated package output.');
  @override
  void flush() => _output.flush();
  @override
  void closeSync() => _output.closeSync();
}

void _decompressPackage(ZipFile zip, _PackageOutput output) {
  if (zip.compressionMethod != CompressionType.deflate) {
    zip.decompress(output);
    return;
  }
  // archive 4.0.x's native "stream" decoder accumulates every decoded chunk.
  // A direct sink is necessary to keep pinned TV imports bounded in memory.
  final compressed = zip.getStream(decompress: false);
  final decoder = ZLibCodec(raw: true).decoder
      .startChunkedConversion(_PackageSink(output));
  try {
    while (!compressed.isEOS) {
      final chunk = compressed.readBytes(65536).toUint8List();
      if (chunk.isEmpty) break;
      decoder.add(chunk);
    }
    decoder.close();
  } catch (_) {
    try {
      decoder.close();
    } catch (_) {}
    rethrow;
  }
}

class _PackageSink implements Sink<List<int>> {
  final _PackageOutput output;
  const _PackageSink(this.output);
  @override
  void add(List<int> bytes) => output.writeBytes(bytes);
  @override
  void close() => output.flush();
}

void unpackChecked(ZipFile zip, File target, File cancellation) {
  final output = _PackageOutput(
    target.path,
    zip.uncompressedSize,
    cancellation,
  );
  try {
    _decompressPackage(zip, output);
    if (output.length != zip.uncompressedSize || output.crc != zip.crc32) {
      throw const FormatException(
        'Package entry checksum or size does not match.',
      );
    }
  } finally {
    output.closeSync();
  }
}
