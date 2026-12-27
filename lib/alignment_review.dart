import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'library.dart';
import 'package_bounds.dart';

String reviewTime(int ms) {
  final sec = ms ~/ 1000;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${sec >= 3600 ? "${sec ~/ 3600}:" : ""}${two(sec ~/ 60 % 60)}:${two(sec % 60)}';
}

class TimingGap {
  const TimingGap(this.start, this.end);
  final int start, end;
  int get length => end - start;
}

class TrackReview {
  final AudioTrack track;
  final int index;
  final cues = <BookCue>[];
  final gaps = <TimingGap>[];
  TrackReview(this.track, this.index);

  void scan() {
    int end = 0;
    for (final cue in cues) {
      if (cue.startMs - end >= 15000) gaps.add(TimingGap(end, cue.startMs));
      end = math.max(end, cue.endMs);
    }
    if (track.durationMs - end >= 15000) {
      gaps.add(TimingGap(end, track.durationMs));
    }
    gaps.sort((a, b) => b.length.compareTo(a.length));
  }

  bool get flagged => cues.isEmpty || gaps.isNotEmpty;

  int near(int position) {
    if (cues.isEmpty) return -1;
    var a = 0, b = cues.length;
    while (a < b) {
      final mid = (a + b) ~/ 2;
      if (cues[mid].startMs <= position) {
        a = mid + 1;
      } else {
        b = mid;
      }
    }
    return math.max(0, a - 1);
  }
}

/// These are evidence for listening checks. Speech recognition coverage and
/// Fast's mapped audio fraction have different denominators.
class AlignmentReview {
  AlignmentReview(this.book) {
    if (book.format != BookFormat.paired) {
      throw const FormatException('Choose a Read & Listen edition.');
    }
    for (final cue in book.cues) {
      tracks[cue.track].cues.add(cue);
    }
    for (final t in tracks) {
      t.scan();
    }
  }
  final ReaderBook book;
  late final tracks = [
    for (final (i, t) in book.tracks.indexed) TrackReview(t, i),
  ];
  late final text = {for (final b in book.blocks) b.id: b.text};
  late final flagged = tracks.where((t) => t.flagged).length;
  late final gaps = tracks.fold<int>(0, (sum, t) => sum + t.gaps.length);
  List<String> get warnings {
    final rows = book.alignment['warnings'];
    return rows is List ? rows.whereType<String>().toList() : [];
  }

  String get metric {
    final data = book.alignment, mapped = data['mappedAudioFraction'];
    if (mapped is num && mapped >= 0 && mapped <= 1) {
      return '${(mapped * 100).toStringAsFixed(1)}% of audio mapped';
    }
    final matched = data['matchedWords'], recognized = data['recognizedWords'];
    if (matched is int &&
        recognized is int &&
        matched >= 0 &&
        recognized > 0 &&
        matched <= recognized) {
      return '$matched of $recognized recognized words matched';
    }
    return '${book.cues.length} word timings';
  }

  String get summary => book.cues.isEmpty
      ? 'No word timings'
      : flagged == 0
      ? 'No long gaps'
      : 'Check $flagged of ${tracks.length} tracks';
}

/// Decode only the bounded manifest. The approved file must be byte-for-byte
/// identical to the one that supplied the review.
Future<({AlignmentReview review, String digest})> inspectPrepared(
  String path,
) => Isolate.run(() async {
  final file = File(path);
  await boundPackageDirectory(file);
  final temp = await Directory.systemTemp.createTemp('dobooks-inspect-');
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final directory = ZipDirectory()..read(input);
    final entries = directory.fileHeaders.where(
      (h) => h.filename == 'book.json',
    );
    if (entries.length != 1) {
      throw const FormatException('Expected one book manifest.');
    }
    final zip = entries.single.file!;
    if (zip.uncompressedSize > 64 * 1024 * 1024 ||
        zip.filename != 'book.json') {
      throw const FormatException('Invalid book manifest.');
    }
    final manifest = File(p.join(temp.path, 'book.json'));
    unpackChecked(zip, manifest, File(p.join(temp.path, 'cancel')));
    final book = ReaderBook.fromJson(
      jsonDecode(await manifest.readAsString()),
      temp.path,
    );
    final review = AlignmentReview(book);
    final digest = (await sha256.bind(file.openRead()).first).toString();
    return (review: review, digest: digest);
  } finally {
    input?.closeSync();
    await temp.delete(recursive: true);
  }
});
