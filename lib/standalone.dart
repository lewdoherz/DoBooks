import 'remote_models.dart' show remoteBookId;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'epub.dart';
import 'library.dart';
import 'm4b.dart';

const audioExtensions = ['mp3', 'm4b', 'm4a', 'wav'];

int naturalFileOrder(String a, String b) {
  final pattern = RegExp(r'\d+|\D+');
  final left = pattern.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final right = pattern.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < left.length && i < right.length; i++) {
    final x = int.tryParse(left[i]), y = int.tryParse(right[i]);
    final result = x != null && y != null
        ? x.compareTo(y)
        : left[i].compareTo(right[i]);
    if (result != 0) return result;
  }
  return left.length != right.length
      ? left.length.compareTo(right.length)
      : a.compareTo(b);
}

typedef SourceFile = ({String name, String path});

String _clean(String? value) =>
    (value ?? '').replaceAll(RegExp(r'[\x00-\x20\x7f]+'), ' ').trim();

/// Encode only referenced media and book.json. Device progress, picker paths
/// and the original EPUB container are never sent to a library.
class LocalEdition {
  final List<int> manifest;
  final Map<String, File> assets;
  final int bytes;
  LocalEdition(this.manifest, this.assets, this.bytes);
}

// Never include private progress, receipt files, or unrelated files under
// the book directory. Preserve the original manifest bytes for edition sync.
Future<LocalEdition> inspectLocalEdition(
  String root,
  String id,
  String hash,
) async {
  final dir = p.join(root, remoteBookId(id));
  Future<File> asset(String path) async {
    final file = File(p.joinAll([dir, ...safeBookPath(path).split('/')]));
    const missing = FormatException('A book file is missing or linked.');
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw missing;
    }
    if (Platform.isAndroid) {
      // Android can expose the app's private files through /data/user/0
      // and /data/data aliases. Check each component below the app root
      // without following a link anywhere in the library.
      for (var folder = file.parent; ; folder = folder.parent) {
        if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          throw missing;
        }
        if (p.equals(folder.path, root)) break;
        if (!p.isWithin(root, folder.path)) throw missing;
      }
    } else if (!p.equals(
      await file.resolveSymbolicLinks(),
      p.normalize(file.absolute.path),
    )) {
      throw missing;
    }
    return file;
  }

  final file = await asset('book.json');
  if (await file.length() > 64 * 1024 * 1024) {
    throw const FormatException();
  }
  final bytes = await file.readAsBytes();
  if (sha256.convert(bytes).toString() != hash) {
    throw const FormatException('Edition changed.');
  }
  final book = ReaderBook.fromJson(jsonDecode(utf8.decode(bytes)), dir);
  if (book.id != id) {
    throw const FormatException('Edition changed.');
  }
  final assets = <String, File>{};
  var size = bytes.length;
  for (final name in {
    ...book.tracks.map((t) => t.path),
    ...book.blocks.map((b) => b.image).nonNulls,
  }) {
    final f = await asset(name);
    size += await f.length();
    assets[name] = f;
  }
  return LocalEdition(bytes, assets, size);
}

Future<void> writePortableBook(
  File target,
  Map<String, dynamic> doc,
  Map<String, File> assets, {
  List<int>? originalManifest,
}) async {
  ReaderBook.fromJson(doc, '');
  final manifest = originalManifest ?? utf8.encode(jsonEncode(doc));
  if (manifest.length > 64 * 1024 * 1024) {
    throw const FormatException('Book text exceeds 64 MiB.');
  }
  final zip = ZipFileEncoder()
    ..create(target.path, modified: DateTime(2000, 1, 1));
  try {
    // A repeat export must have the same digest for byte-range resume.
    final fixed = DateTime(2000, 1, 1).millisecondsSinceEpoch ~/ 1000;
    zip.addArchiveFile(
      ArchiveFile.bytes('book.json', manifest)..lastModTime = fixed,
    );
    for (final file in assets.entries) {
      final input = InputFileStream(file.value.path);
      try {
        zip.addArchiveFile(
          ArchiveFile.stream(safeBookPath(file.key), input)
            ..lastModTime = fixed
            ..compression = CompressionType.none,
        );
      } finally {
        input.closeSync();
      }
    }
  } finally {
    await zip.close();
  }
}

Future<void> exportStandalone(ReaderBook book, File target) =>
    Isolate.run(() async {
      if (book.format == BookFormat.paired || book.isRemote) {
        throw const FormatException('Select a local standalone book.');
      }
      final doc = jsonDecode(
        await File(book.resolve('book.json')).readAsString(),
      ) as Map<String, dynamic>;
      final assets = <String, File>{
        for (final track in book.tracks)
          track.path: File(book.resolve(track.path)),
        for (final image in book.blocks.map((b) => b.image).nonNulls)
          image: File(book.resolve(image)),
      };
      await writePortableBook(target, doc, assets);
    });

/// Run the parsers, hashing and ZIP writer in an isolate.
Future<void> createStandalone(
  List<SourceFile> files,
  Directory staging,
  File target,
) async {
  if (files.isEmpty || files.length > 5000) {
    throw const FormatException('Choose one ebook or up to 5,000 recordings.');
  }
  final ebook = p.extension(files.first.name).toLowerCase() == '.epub';
  final assets = <String, File>{};
  final tracks = <Map<String, dynamic>>[];
  final blocks = <Map<String, dynamic>>[];
  String title = '', author = '';
  if (ebook) {
    if (files.length != 1) {
      throw const FormatException('Choose one EPUB at a time.');
    }
    final data = await parseEpub(File(files.single.path), staging);
    title = _clean(data.title);
    author = _clean(data.author);
    assets.addAll(data.images);
    blocks.addAll(data.blocks);
  } else {
    for (final (i, input) in files.indexed) {
      final file = File(input.path);
      final ext = p.extension(input.name).toLowerCase();
      if (!audioExtensions.map((e) => '.$e').contains(ext)) {
        throw const FormatException('Choose MP3, M4B, M4A or WAV recordings.');
      }
      AudioMetadata meta;
      try {
        meta = readMetadata(file);
      } catch (_) {
        throw FormatException(
          'Could not read ${input.name}. Choose a playable, unprotected recording.',
        );
      }
      final ms = meta.duration?.inMilliseconds ?? 0;
      if (ms <= 0) {
        throw FormatException(
          'Could not determine the duration of ${input.name}.',
        );
      }
      final name = _clean(meta.title);
      if (i == 0) {
        title = _clean(meta.album);
        if (title.isEmpty && files.length == 1) title = name;
        author = _clean(meta.albumArtist);
        if (author.isEmpty) author = _clean(meta.artist);
      }
      final relative = 'audio/$i${ext == '.m4b' ? '.m4a' : ext}';
      final chapters = ext == '.m4b' || ext == '.m4a'
          ? readM4bChapters(file, ms)
          : const <AudioChapter>[];
      tracks.add({
        if (chapters.isNotEmpty)
          'chapters': [for (final c in chapters) c.toJson()],
        'path': relative,
        'title': name.isNotEmpty
            ? name
            : _clean(p.basenameWithoutExtension(input.name)),
        'durationMs': ms,
      });
      assets[relative] = file;
    }
  }
  if (title.isEmpty) {
    title = _clean(p.basenameWithoutExtension(files.first.name));
  }
  if (title.isEmpty || title.length > 4096 || author.length > 4096) {
    throw const FormatException('Missing or oversized book metadata.');
  }
  final doc = <String, dynamic>{
    'schemaVersion': 1,
    'format': ebook ? 'ebook' : 'audiobook',
    'title': title,
    'author': author,
    'blocks': blocks,
    'tracks': tracks,
    'cues': [],
    'alignment': <String, dynamic>{},
  };
  final digests = [
    for (final asset in assets.values)
      (await sha256.bind(asset.openRead()).first).toString(),
  ];
  final digest = sha256.convert(utf8.encode(jsonEncode([doc, digests])));
  doc['id'] = '${ebook ? "epub" : "audio"}-$digest';
  await writePortableBook(target, doc, assets);
}

class BookInput {
  final String name;
  final String? path;
  final PlatformFile? picked;
  BookInput.pick(PlatformFile f) : name = f.name, path = f.path, picked = f;
  BookInput.drop(String file)
    : name = p.basename(file),
      path = file,
      picked = null;
  String get extension => p.extension(name).toLowerCase();
}

Future<ReaderBook> importStandalone(
  BookLibrary library,
  List<BookInput> selection, {
  Future<void> Function(String path)? publish,
  bool Function()? isCancelled,
  Future<void> Function()? beforeInstall,
}) async {
  // Startup recovery already owns the .import- namespace under books.
  final temp = await library.root.createTemp('.import-add-');
  try {
    final files = <SourceFile>[];
    var bytes = 0;
    for (final f in selection) {
      bytes +=
          f.picked?.lengthSync() ??
          (f.path == null ? 0 : await File(f.path!).length());
    }
    if (bytes > 0 &&
        await library.freeBytes() < 2 * bytes + importReserveBytes) {
      throw const FileSystemException(
        'Free space for the temporary package and the installed book is required.',
      );
    }
    for (final item in selection) {
      var path = item.path;
      if (path == null || path.startsWith('content:')) {
        path = p.join(
          temp.path,
          'source-${files.length}${p.extension(p.basename(item.name))}',
        );
        await item.picked!.readAsByteStream().cast<List<int>>().pipe(
          File(path).openWrite(),
        );
      }
      files.add((name: p.basename(item.name), path: path));
    }
    final target = File(p.join(temp.path, 'standalone.abook'));
    if (isCancelled?.call() == true) {
      throw const FileSystemException('Book import cancelled.');
    }
    await Isolate.run(() => createStandalone(files, temp, target));
    final book = await library.importPackage(
      target.path,
      isCancelled: isCancelled,
      beforeCommit: beforeInstall,
    );
    await publish?.call(target.path);
    return book;
  } finally {
    await temp.delete(recursive: true);
  }
}
