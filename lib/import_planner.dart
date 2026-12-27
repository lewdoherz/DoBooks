import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import 'standalone.dart';

const bookExtensions = ['epub', 'abook', ...audioExtensions];

String pathKey(String path) {
  final value = p.normalize(p.absolute(path));
  return Platform.isWindows ? value.toLowerCase() : value;
}

class ImportFile {
  final String path;
  final int bytes, modified;
  const ImportFile(this.path, this.bytes, this.modified);

  String get name => p.basename(path);
  String get stem => p.basenameWithoutExtension(name);
  String get ext => p.extension(path).toLowerCase();
  String get key => pathKey(path);
  String get stamp => '$bytes:$modified';
  bool get audio =>
      ext.isNotEmpty && audioExtensions.contains(ext.substring(1));
  bool get supported =>
      ext.isNotEmpty && bookExtensions.contains(ext.substring(1));
  List<Object> toJson() => [path, bytes, modified];
  factory ImportFile.fromJson(List row) => ImportFile(row[0], row[1], row[2]);
  factory ImportFile.stat(String path) {
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw FileSystemException('File unavailable', path);
    }
    final s = File(path).statSync();
    return ImportFile(path, s.size, s.modified.microsecondsSinceEpoch);
  }
  bool get current {
    try {
      return ImportFile.stat(path).stamp == stamp;
    } on FileSystemException {
      return false;
    }
  }
}

/// Never follow links into another tree. A partial directory listing must not
/// turn the first few tracks of an unavailable book into a complete album.
List<ImportFile> scanSources(List<String> paths, String privateDir) {
  final result = <String, ImportFile>{};
  final visited = <String>{};
  final skip = pathKey(privateDir);
  void visit(String path, {bool selected = false}) {
    final key = pathKey(path);
    if (key == skip ||
        p.isWithin(skip, key) ||
        (!selected && p.basename(path).startsWith('.'))) {
      return;
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      if (!visited.add(key)) return;
      for (final entry in Directory(path).listSync(followLinks: false)) {
        if (entry is! Link) visit(entry.path);
      }
    } else if (type == FileSystemEntityType.file) {
      final source = ImportFile.stat(path);
      if (source.supported) result[key] = source;
      if (result.length > 10000) {
        throw const FormatException(
          'Choose a smaller folder with up to 10,000 book files.',
        );
      }
    } else if (type == FileSystemEntityType.notFound || selected) {
      throw FileSystemException('Source missing or unavailable', path);
    }
  }

  for (final path in paths) {
    visit(path, selected: true);
  }
  return result.values.toList()
    ..sort((a, b) => naturalFileOrder(a.path, b.path));
}

typedef ImportTags = ({String album, String artist, int disc, int track});
ImportTags _tags(ImportFile file) {
  try {
    final data = readMetadata(File(file.path));
    return (
      album: (data.album ?? '').trim(),
      artist: (data.albumArtist ?? data.artist ?? '').trim(),
      disc: data.discNumber ?? 0,
      track: data.trackNumber ?? 0,
    );
  } catch (_) {
    // The actual import reports invalid recordings independently.
    return (album: '', artist: '', disc: 0, track: 0);
  }
}

class ImportGroup {
  final List<ImportFile> files;
  final String title;
  final String? review;
  const ImportGroup(this.files, this.title, {this.review});
  bool get pair => files.length > 1 && files.first.ext == '.epub';
  String get kind => pair
      ? 'Possible pair'
      : files.first.ext == '.epub'
      ? 'Ebook'
      : files.first.ext == '.abook'
      ? 'Prepared book'
      : 'Audiobook';
}

final _disc = RegExp(r'^(?:cd|disc|disk)[ ._-]*(\d+)$', caseSensitive: false);
final _chapter = RegExp(
  r'^(.*?)(?:^|[ ._-]+)(?:chapter|chap|ch|track|part|pt)[ ._-]*\d+(?:\b.*)?$',
  caseSensitive: false,
);
final _number = RegExp(r'^(\d{1,4})(?:$|[ ._-]+.+)');
String _norm(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s._-]+'), ' ').trim();

/// Android's private staging has one directory per document. These synthetic
/// parents have no significance for grouping or for book titles.
List<ImportGroup> planImports(
  List<ImportFile> files, {
  bool picked = false,
  bool explicit = false,
  ImportTags Function(ImportFile) tags = _tags,
}) {
  final result = <ImportGroup>[];
  final ebooks = <ImportFile>[];
  final audio = <ImportGroup>[];
  final buckets = <(String, String, String), List<ImportFile>>{};
  final metadata = <ImportFile, ImportTags>{};
  String folder(ImportFile f) {
    if (picked) return '';
    final dir = p.dirname(f.path);
    return _disc.hasMatch(p.basename(dir)) ? p.dirname(dir) : dir;
  }

  int disc(ImportFile f) =>
      int.tryParse(_disc.firstMatch(p.basename(p.dirname(f.path)))?[1] ?? '') ??
      metadata[f]!.disc;
  for (final f in files) {
    if (f.ext == '.abook') {
      result.add(ImportGroup([f], f.stem));
      continue;
    }
    if (f.ext == '.epub') {
      ebooks.add(f);
      continue;
    }
    if (!f.audio) continue;
    final t = metadata[f] = tags(f);
    final numbered = _number.hasMatch(f.stem);
    final prefix = numbered ? null : _chapter.firstMatch(f.stem)?[1];
    // Bare suffix numbers (e.g. Foundation 1, Foundation 2) may be volumes.
    final id = t.album.isNotEmpty
        ? 'album:${_norm(t.album)}'
        : prefix != null
        ? 'chapter:${_norm(prefix)}'
        : numbered && f.ext != '.m4b'
        ? 'numbered'
        : f.key;
    final key = (folder(f), id, t.album.isEmpty ? '' : _norm(t.artist));
    (buckets[key] ??= []).add(f);
  }
  for (final entry in buckets.entries) {
    final tracks = entry.value;
    final tagged = tracks.every((f) => metadata[f]!.track > 0);
    tracks.sort((a, b) {
      final d = disc(a).compareTo(disc(b));
      if (d != 0) return d;
      if (tagged) {
        final order = metadata[a]!.track.compareTo(metadata[b]!.track);
        if (order != 0) return order;
      }
      return naturalFileOrder(a.name, b.name);
    });
    final first = tracks.first;
    final album = metadata[first]!.album;
    final prefix = _chapter.firstMatch(first.stem)?[1]?.trim() ?? '';
    final parent = p.basename(folder(first));
    final title = album.isNotEmpty
        ? album
        : tracks.length == 1
        ? first.stem
        : prefix.isNotEmpty
        ? prefix
        : parent.isNotEmpty
        ? parent
        : first.stem;
    final uncertain =
        tracks.length > 1 &&
        ((entry.key.$2 == 'numbered' &&
                tracks.any((f) => !RegExp(r'^\d+$').hasMatch(f.stem))) ||
            (picked && album.isEmpty && prefix.isEmpty) ||
            (tracks.any((f) => f.ext == '.m4b') && !tagged) ||
            (tagged &&
                tracks
                        .map((f) => (disc(f), metadata[f]!.track))
                        .toSet()
                        .length !=
                    tracks.length));
    audio.add(
      ImportGroup(
        tracks,
        title,
        review: uncertain
            ? 'Check that these recordings belong together.'
            : null,
      ),
    );
  }
  final used = <ImportGroup>{};

  // Index the aliases once. A flat folder with thousands of EPUBs and
  // recordings must not require comparing every EPUB to every track group.
  final aliases = <(String, String), Set<ImportGroup>>{};
  final byFolder = <String, List<ImportGroup>>{};
  final ebookCounts = <String, int>{};
  for (final e in ebooks) {
    ebookCounts.update(folder(e), (v) => v + 1, ifAbsent: () => 1);
  }
  for (final a in audio) {
    final dir = folder(a.files.first);
    final base = _norm(p.basename(dir));
    (byFolder[dir] ??= []).add(a);
    void alias(String directory, String stem) {
      if (stem.isNotEmpty) {
        (aliases[(directory, stem)] ??= {}).add(a);
      }
    }

    alias(dir, _norm(a.title));
    alias(dir, _norm(a.files.first.stem));
    if (!picked) {
      alias(dir, base);
      alias(p.dirname(dir), base);
      if (['audio', 'audiobook'].contains(base)) {
        (byFolder[p.dirname(dir)] ??= []).add(a);
        alias(p.dirname(dir), _norm(a.title));
        alias(p.dirname(dir), _norm(a.files.first.stem));
      }
    }
  }
  final candidates = <ImportFile, ImportGroup>{};
  final uses = <ImportGroup, int>{};
  for (final e in ebooks) {
    final dir = folder(e);
    final found = aliases[(dir, _norm(e.stem))];
    final adjacent = byFolder[dir];
    final match = found != null
        ? found.singleOrNull
        : explicit && ebookCounts[dir] == 1
        ? adjacent?.singleOrNull
        : null;
    if (match != null) {
      candidates[e] = match;
      uses.update(match, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  for (final e in ebooks) {
    final a = candidates[e];
    if (a != null && uses[a] == 1) {
      used.add(a);
      result.add(
        ImportGroup(
          [e, ...a.files],
          e.stem,
          review: 'Choose how to add the ebook and narration.',
        ),
      );
    } else {
      result.add(ImportGroup([e], e.stem));
    }
  }
  result.addAll(audio.where((a) => !used.contains(a)));
  return result..sort((a, b) => naturalFileOrder(a.title, b.title));
}
