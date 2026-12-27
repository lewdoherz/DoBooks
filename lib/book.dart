import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

String safeBookPath(String relative) {
  if (relative.isEmpty ||
      relative.contains('\\') ||
      relative.startsWith('/') ||
      RegExp(r'[\x00-\x1f:<>\"|?*]').hasMatch(relative) ||
      relative
          .split('/')
          .any(
            (part) =>
                part.isEmpty ||
                part.endsWith('.') ||
                part.endsWith(' ') ||
                RegExp(
                  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
                  caseSensitive: false,
                ).hasMatch(part),
          )) {
    throw const FormatException('Package contains an unsafe path.');
  }
  return relative;
}

Map<String, dynamic> _object(dynamic value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Expected a book object.');
  }
  return value;
}

String _string(dynamic value) {
  if (value is! String) throw const FormatException('Expected book text.');
  return value;
}

int _integer(dynamic value) {
  if (value is! int || value < 0) {
    throw const FormatException('Invalid book timing or offset.');
  }
  return value;
}

List<dynamic> _list(dynamic value) {
  if (value is! List) throw const FormatException('Expected a book list.');
  return value;
}

class BookRun {
  final String text;
  final bool bold, italic, underline, monospace, strike;
  const BookRun({
    required this.text,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.monospace = false,
    this.strike = false,
  });
  factory BookRun.fromJson(Map<String, dynamic> json) => BookRun(
    text: _string(json['text']),
    bold: json['bold'] == true,
    italic: json['italic'] == true,
    underline: json['underline'] == true,
    monospace: json['monospace'] == true,
    strike: json['strike'] == true,
  );
}

class BookBlock {
  final String id, chapter, kind;
  final List<BookRun> runs;
  final String? image;
  late final String text = runs.map((run) => run.text).join();
  BookBlock({
    required this.id,
    required this.chapter,
    required this.kind,
    required this.runs,
    this.image,
  });
  factory BookBlock.fromJson(Map<String, dynamic> json) {
    final kind = _string(json['kind']);
    if (!{'p', 'h1', 'h2', 'h3', 'blockquote', 'li', 'image'}.contains(kind)) {
      throw const FormatException('Unsupported ebook block.');
    }
    return BookBlock(
      id: _string(json['id']),
      chapter: _string(json['chapter']),
      kind: kind,
      runs: _list(json['runs'])
          .map((run) => BookRun.fromJson(_object(run)))
          .toList(),
      image: json['image'] == null
          ? null
          : safeBookPath(_string(json['image'])),
    );
  }
}

class AudioChapter {
  const AudioChapter(this.startMs, this.title);
  final int startMs;
  final String title;
  Map<String, dynamic> toJson() => {'startMs': startMs, 'title': title};
  static List<AudioChapter> parse(dynamic value, int duration) {
    if (value == null) return const [];
    final list = _list(value);
    if (list.length > 4096) {
      throw const FormatException('Too many audio chapters.');
    }
    final chapters = <AudioChapter>[];
    for (final raw in list) {
      final data = _object(raw);
      final start = _integer(data['startMs']),
          title = _string(data['title']).trim();
      if (start >= duration ||
          title.isEmpty ||
          title.length > 512 ||
          (chapters.isNotEmpty && chapters.last.startMs >= start)) {
        throw const FormatException('Invalid audio chapter.');
      }
      chapters.add(AudioChapter(start, title));
    }
    return List.unmodifiable(chapters);
  }
}

class AudioTrack {
  final List<AudioChapter> chapters;
  int chapterAt(int position) {
    int a = 0, b = chapters.length;
    while (a < b) {
      final mid = (a + b) ~/ 2;
      if (chapters[mid].startMs <= position) {
        a = mid + 1;
      } else {
        b = mid;
      }
    }
    return a - 1;
  }

  String titleAt(int position) {
    final index = chapterAt(position);
    return index < 0 ? title : chapters[index].title;
  }

  final String path, title;
  final int durationMs;
  const AudioTrack({
    this.chapters = const [],
    required this.path,
    required this.title,
    required this.durationMs,
  });
  factory AudioTrack.fromJson(Map<String, dynamic> json) => AudioTrack(
    chapters: AudioChapter.parse(
      json['chapters'],
      _integer(json['durationMs']),
    ),
    path: safeBookPath(_string(json['path'])),
    title: _string(json['title']),
    durationMs: _integer(json['durationMs']),
  );
}

class BookCue {
  final int track, startMs, endMs, start, end;
  final String blockId;
  const BookCue({
    required this.track,
    required this.startMs,
    required this.endMs,
    required this.blockId,
    required this.start,
    required this.end,
  });
  factory BookCue.fromJson(Map<String, dynamic> json) => BookCue(
    track: _integer(json['track']),
    startMs: _integer(json['startMs']),
    endMs: _integer(json['endMs']),
    blockId: _string(json['blockId']),
    start: _integer(json['start']),
    end: _integer(json['end']),
  );
}

enum BookFormat {
  paired('Read & Listen'),
  ebook('Ebook'),
  audiobook('Audiobook');

  final String label;
  const BookFormat(this.label);
  bool get text => this != audiobook;
  bool get audio => this != ebook;

  static BookFormat parse(Object? value) => switch (value) {
    null || 'paired' => paired,
    'ebook' => ebook,
    'audiobook' => audiobook,
    _ => throw const FormatException('Unknown book format.'),
  };
}

class ReaderBook {
  BookFormat get format => tracks.isEmpty
      ? BookFormat.ebook
      : blocks.isEmpty
      ? BookFormat.audiobook
      : BookFormat.paired;
  final String id, title, author, directory;
  final List<BookBlock> blocks;
  final List<AudioTrack> tracks;
  final List<BookCue> cues;
  final Map<String, dynamic> alignment;
  final Map<String, Uri> mediaUris;
  final Stream<String>? mediaErrors;
  ReaderBook({
    required this.id,
    required this.title,
    required this.author,
    required this.directory,
    required this.blocks,
    required this.tracks,
    required this.cues,
    required this.alignment,
    this.mediaUris = const {},
    this.mediaErrors,
  });

  factory ReaderBook.fromJson(
    Map<String, dynamic> json,
    String directory, {
    List<BookCue>? indexedCues,
  }) {
    if (json['schemaVersion'] != 1) {
      throw const FormatException('Unsupported book package version.');
    }
    final id = _string(json['id']);
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id)) {
      throw const FormatException('Invalid book ID.');
    }
    safeBookPath(id);
    final blocks = _list(json['blocks'])
        .map((value) => BookBlock.fromJson(_object(value)))
        .toList();
    final tracks = _list(json['tracks'])
        .map((value) => AudioTrack.fromJson(_object(value)))
        .toList();
    final cues =
        indexedCues ??
        _list(json['cues'])
            .map((value) => BookCue.fromJson(_object(value)))
            .toList();
    final format = BookFormat.parse(json['format']);
    if (blocks.isNotEmpty != format.text ||
        tracks.isNotEmpty != format.audio ||
        (format != BookFormat.paired && cues.isNotEmpty) ||
        (format == BookFormat.audiobook &&
            tracks.any((t) => t.durationMs <= 0))) {
      throw const FormatException(
        'Book contents do not match the declared format.',
      );
    }
    final byId = <String, BookBlock>{};
    for (final block in blocks) {
      if (block.id.isEmpty || byId.containsKey(block.id)) {
        throw const FormatException('Duplicate ebook block.');
      }
      byId[block.id] = block;
      if (block.kind == 'image' && block.image == null) {
        throw const FormatException('Missing ebook image.');
      }
    }
    BookCue? previous;
    for (final cue in cues) {
      final block = byId[cue.blockId];
      if (cue.track >= tracks.length ||
          cue.endMs <= cue.startMs ||
          block == null ||
          cue.end <= cue.start ||
          cue.end > block.text.length ||
          (tracks[cue.track].durationMs > 0 &&
              cue.endMs > tracks[cue.track].durationMs + 1000) ||
          (previous != null &&
              (cue.track < previous.track ||
                  (cue.track == previous.track &&
                      cue.startMs < previous.startMs)))) {
        throw const FormatException('Invalid or unordered book alignment.');
      }
      previous = cue;
    }
    return ReaderBook(
      id: id,
      title: _string(json['title']),
      author: _string(json['author']),
      directory: directory,
      blocks: blocks,
      tracks: tracks,
      cues: cues,
      alignment: _object(json['alignment']),
    );
  }

  static Future<ReaderBook> load(String directory) async {
    final file = File(p.join(directory, 'book.json'));
    if (await file.length() > 64 * 1024 * 1024) {
      throw const FormatException('Book manifest exceeds 64 MiB.');
    }
    return ReaderBook.fromJson(
      _object(jsonDecode(await file.readAsString())),
      directory,
    );
  }

  bool get isRemote => mediaUris.isNotEmpty;

  String resolve(String relative) =>
      p.joinAll([directory, ...safeBookPath(relative).split('/')]);

  // Index of the last word that has started in this recording, even if it
  // has already ended. Does not cross a track boundary.
  int cueIndexAtOrBefore(int track, int positionMs) {
    var low = 0;
    var high = cues.length;
    while (low < high) {
      final middle = low + ((high - low) >> 1);
      final cue = cues[middle];
      if (cue.track < track ||
          (cue.track == track && cue.startMs <= positionMs)) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low > 0 && cues[low - 1].track == track ? low - 1 : -1;
  }

  BookCue? cueAt(int track, int positionMs) {
    final index = cueIndexAtOrBefore(track, positionMs);
    if (index < 0) return null;
    final cue = cues[index];
    return positionMs < cue.endMs ? cue : null;
  }
}

class ReadingProgress {
  final int track, positionMs;
  final double speed;
  // Local only. A newly adopted position from another device is always exact.
  final int? pausedAtMs;
  const ReadingProgress({
    this.pausedAtMs,
    this.track = 0,
    this.positionMs = 0,
    this.speed = 1,
  });
  factory ReadingProgress.fromJson(Map<String, dynamic> json) {
    final speed = json['speed'];
    return ReadingProgress(
      pausedAtMs: json['pausedAtMs'] is int ? json['pausedAtMs'] as int : null,
      track: _integer(json['track']),
      positionMs: _integer(json['positionMs']),
      speed: speed is num && speed.isFinite && speed >= 0.5 && speed <= 3
          ? speed.toDouble()
          : 1,
    );
  }
  Map<String, dynamic> toJson() => {
    'track': track,
    if (pausedAtMs != null) 'pausedAtMs': pausedAtMs,
    'positionMs': positionMs,
    'speed': speed,
  };
}
