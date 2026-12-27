import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'book.dart';
import 'chapters.dart';
import 'library.dart';
import 'preparation_queue.dart';
import 'remote_library.dart';
import 'standalone.dart';
import 'remote_media.dart' show remoteNonce;

enum WordEdge { both, start, end }

enum TimingScope { word, paragraph, chapter }

String clockMs(int ms) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${ms >= 3600000 ? "${ms ~/ 3600000}:" : ""}${two(ms ~/ 60000 % 60)}:${two(ms ~/ 1000 % 60)}.${(ms % 1000).toString().padLeft(3, '0')}';
}

extension CueTiming on BookCue {
  (String, int, int) get location => (blockId, start, end);
  bool same(BookCue c) =>
      location == c.location &&
      track == c.track &&
      startMs == c.startMs &&
      endMs == c.endMs;
  BookCue shift(int by, {int? recording}) => BookCue(
    track: recording ?? track,
    startMs: startMs + by,
    endMs: endMs + by,
    blockId: blockId,
    start: start,
    end: end,
  );
  Map<String, dynamic> encode() => {
    'track': track,
    'startMs': startMs,
    'endMs': endMs,
    'blockId': blockId,
    'start': start,
    'end': end,
  };
}

class ChapterDiff {
  ChapterDiff(List<BookCue> before, List<BookCue> after) {
    final old = <(String, int, int), List<BookCue>>{};
    for (final c in before) {
      (old[c.location] ??= []).add(c);
    }
    for (final c in after.reversed) {
      final matches = old[c.location];
      if (matches == null || matches.isEmpty) {
        added++;
      } else {
        final a = matches.removeLast();
        pairs[c] = a;
        if (!c.same(a)) moved++;
      }
    }
    removed = before.length - pairs.length;
  }
  final pairs = <BookCue, BookCue>{};
  int moved = 0, added = 0, removed = 0;
  String get summary => '$moved shifted  ·  $added added  ·  $removed removed';
}

typedef ClipRange = ({int track, int start, int end});
typedef _Edits = Map<int, List<BookCue>>;

/// The original is immutable. Each history entry references only the chapters
/// replaced so far. Chapter boundaries use block order, never just the title.
class TimingDraft {
  TimingDraft(this.book) : index = ChapterIndex(book) {
    if (book.format != BookFormat.paired || book.isRemote) {
      throw const FormatException('Download the Read & Listen book first.');
    }
    for (final c in book.cues) {
      original[section(c)].add(c);
    }
  }
  final ReaderBook book;
  final ChapterIndex index;
  late final original = List.generate(index.entries.length, (_) => <BookCue>[]);
  int section(BookCue c) => index.forBlock(index.blocks[c.blockId]!);
  String line(BookCue c) => book.blocks[index.blocks[c.blockId]!].text;
  String word(BookCue c) => line(c).substring(c.start, c.end);
  final _undo = <_Edits>[], _redo = <_Edits>[];
  _Edits _changes = {};
  int get count => _changes.length;
  bool changed(int i) => _changes.containsKey(i);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  void undo() {
    if (canUndo) {
      _redo.add(_changes);
      _changes = _undo.removeLast();
    }
  }

  void redo() {
    if (canRedo) {
      _undo.add(_changes);
      _changes = _redo.removeLast();
    }
  }

  List<BookCue> cues(int i) => _changes[i] ?? original[i];

  List<BookCue> _merge(_Edits changes) {
    final out = <BookCue>[];
    final seen = <int>{};
    for (final c in book.cues) {
      final i = section(c), replacement = changes[i];
      if (replacement == null) {
        out.add(c);
      } else if (seen.add(i)) {
        out.addAll(replacement);
      }
    }
    if (book.cues.isEmpty && original.length == 1 && changes[0] != null) {
      out.addAll(changes[0]!);
    }
    for (int i = 1; i < out.length; i++) {
      final a = out[i - 1], b = out[i];
      if (a.track > b.track || (a.track == b.track && a.startMs > b.startMs)) {
        throw const FormatException(
          'That would cross another timing. Try a smaller adjustment.',
        );
      }
    }
    return out;
  }

  List<BookCue> get merged => _merge(_changes);

  void _check(int i, List<BookCue> values) {
    if (i < 0 ||
        i >= original.length ||
        values.isEmpty ||
        (original[i].isEmpty && original.length > 1)) {
      throw const FormatException(
        'No reliable recording range for this chapter.',
      );
    }
    for (final c in values) {
      if (c.track < 0 ||
          c.track >= book.tracks.length ||
          !index.blocks.containsKey(c.blockId) ||
          section(c) != i ||
          c.start < 0 ||
          c.end <= c.start ||
          c.end > line(c).length ||
          c.startMs < 0 ||
          c.endMs <= c.startMs ||
          (c.endMs > book.tracks[c.track].durationMs &&
              !original[i].any((a) => a.same(c)))) {
        throw const FormatException(
          'A timing falls outside the chapter or recording.',
        );
      }
    }
  }

  void _set(int i, List<BookCue> values) {
    final before = original[i];
    final next = {..._changes};
    if (before.length == values.length &&
        values.indexed.every((e) => before[e.$1].same(e.$2))) {
      next.remove(i);
    } else {
      _check(i, values);
      next[i] = List.unmodifiable(values);
    }
    _merge(next);
    _undo.add(_changes);
    if (_undo.length > 30) _undo.removeAt(0);
    _redo.clear();
    _changes = next;
  }

  void reset(int i) => _set(i, original[i]);

  void shift(
    int i,
    int at,
    TimingScope scope,
    int by, {
    WordEdge edge = WordEdge.both,
  }) {
    if (by == 0) return;
    final items = cues(i), focus = items[at];
    bool applies(BookCue c) => switch (scope) {
      TimingScope.word => c == focus,
      TimingScope.paragraph => c.blockId == focus.blockId,
      TimingScope.chapter => true,
    };
    BookCue move(BookCue c) {
      if (scope != TimingScope.word || edge == WordEdge.both) {
        return c.shift(by);
      }
      return BookCue(
        track: c.track,
        blockId: c.blockId,
        start: c.start,
        end: c.end,
        startMs: c.startMs + (edge == WordEdge.start ? by : 0),
        endMs: c.endMs + (edge == WordEdge.end ? by : 0),
      );
    }

    final next = [for (final c in items) applies(c) ? move(c) : c];
    // Don't introduce or enlarge overlaps, including at chapter edges.
    final changed = {
      for (final (k, c) in items.indexed)
        if (applies(c)) c: next[k],
    };
    BookCue? prev;
    for (final c in merged) {
      final a = prev;
      if (a != null &&
          a.track == c.track &&
          (changed.containsKey(a) != changed.containsKey(c)) &&
          (changed[a] ?? a).endMs - (changed[c] ?? c).startMs >
              math.max(0, a.endMs - c.startMs)) {
        throw const FormatException(
          'That would overlap a neighbouring word. Use a smaller shift or a wider selection.',
        );
      }
      prev = c;
    }
    _set(i, next);
  }

  /// Use the installed timings for stable limits even after prior edits.
  /// No guessed ranges for interleaved or completely unanchored chapters.
  List<ClipRange> ranges(int i) {
    final items = original[i];
    if (items.isEmpty && original.length > 1) {
      throw const FormatException(
        'This chapter has no timing anchors. Prepare the whole book first.',
      );
    }
    final all = book.cues;
    final first = items.isEmpty ? 0 : all.indexOf(items.first);
    final last = first + items.length - 1;
    if (items.isNotEmpty && all[last] != items.last) {
      throw const FormatException(
        'This chapter overlaps other sections. Prepare the whole book instead.',
      );
    }
    final prev = first == 0 ? null : all[first - 1],
        next = all.elementAtOrNull(last + 1);
    final lo = items.firstOrNull?.track ?? 0;
    final hi = items.lastOrNull?.track ?? book.tracks.length - 1;
    final slices = <ClipRange>[];
    for (int t = lo; t <= hi; t++) {
      final duration = book.tracks[t].durationMs;
      final start = prev?.track == t ? prev!.endMs : 0;
      final end = next?.track == t
          ? math.min(duration, next!.startMs)
          : duration;
      if (end <= start ||
          (t == lo && items.isNotEmpty && start > items.first.startMs) ||
          (t == hi &&
              items.isNotEmpty &&
              next?.track == t &&
              end < items.last.endMs)) {
        throw const FormatException(
          'Chapter boundaries overlap or have no usable duration.',
        );
      }
      slices.add((track: t, start: start, end: end));
    }
    return slices;
  }

  Future<List<BookCue>> reprocess(
    int i,
    Map<String, dynamic> options,
    void Function(String, double?) progress,
    void Function(void Function()) register, {
    PreparationRunner runner = runPreparation,
  }) async {
    final slices = ranges(i);
    final dir = await Directory.systemTemp.createTemp('dobooks-chapter-');
    try {
      final output = File(p.join(dir.path, 'timing.json'));
      final blocks = book.blocks.sublist(
        index.entries[i].block,
        index.entries.elementAtOrNull(i + 1)?.block,
      );
      await runner(
        {
          ...options,
          'engine': 'precision',
          'action': 'chapter',
          'output': output.path,
          'audio': [
            for (final s in slices) book.resolve(book.tracks[s.track].path),
          ],
          'ranges': [
            for (final s in slices) [s.start, s.end],
          ],
          'blocks': [
            for (final b in blocks)
              {
                'id': b.id,
                'kind': b.kind,
                'runs': [
                  {'text': b.text},
                ],
              },
          ],
        },
        progress,
        register,
      );
      if (await output.length() > 64 * 1024 * 1024) {
        throw const FormatException('Chapter result too large.');
      }
      final result = jsonDecode(await output.readAsString());
      final next = <BookCue>[];
      for (final raw in result['cues'] as List) {
        final cue = BookCue.fromJson(raw);
        final s = slices.elementAtOrNull(cue.track);
        if (s == null || cue.endMs > s.end - s.start) {
          throw const FormatException(
            'Worker timing is outside the recording range.',
          );
        }
        next.add(cue.shift(s.start, recording: s.track));
      }
      _check(i, next);
      _merge({..._changes, i: next});
      return next;
    } finally {
      await dir.delete(recursive: true);
    }
  }

  void accept(int i, List<BookCue> proposal) => _set(i, proposal);

  String? _hash;
  File? _file;
  bool get persistent => _file != null;
  Future<void> open(BookLibrary library) async {
    if (!p.equals(
      p.join(library.root.path, safeBookPath(book.id)),
      book.directory,
    )) {
      throw const FormatException('Check the installed edition.');
    }
    final hash = await RemoteLibrary.manifestHash(book);
    final file = File(
      p.join(library.root.parent.path, 'timing-drafts', '$hash.json'),
    );
    if (await file.exists()) {
      try {
        if (await file.length() > 64 * 1024 * 1024) {
          throw const FormatException();
        }
        final doc = jsonDecode(await file.readAsString());
        if (doc['base'] != hash) throw const FormatException();
        final restored = <int, List<BookCue>>{};
        for (final row in (doc['edits'] as Map).entries) {
          final i = int.parse(row.key);
          final values = [
            for (final c in row.value as List) BookCue.fromJson(c),
          ];
          _check(i, values);
          restored[i] = values;
        }
        _merge(restored);
        _changes = restored;
      } catch (_) {
        throw const FormatException(
          'Cannot open this timing draft. The original and draft are untouched.',
        );
      }
    }
    _hash = hash;
    _file = file;
  }

  Future<void> persist() async {
    final file = _file;
    if (file == null) return;
    if (count == 0) {
      if (await file.exists()) await file.delete();
      return;
    }
    final data = jsonEncode({
      'base': _hash,
      'edits': {
        for (final e in _changes.entries)
          '${e.key}': [for (final c in e.value) c.encode()],
      },
    });
    if (utf8.encode(data).length > 64 * 1024 * 1024) {
      throw const FormatException('Draft exceeds 64 MiB.');
    }
    await file.parent.create(recursive: true);
    await File('${file.path}.tmp')
        .writeAsString(data, flush: true)
        .then((f) => f.rename(file.path));
  }

  Future<ReaderBook> install(BookLibrary library) async {
    if (count == 0 || _hash == null) {
      throw const FormatException('Make a change first.');
    }
    final id = 'timing_${remoteNonce()}';
    final dir = await library.root.parent.createTemp('timing-');
    try {
      final path = p.join(dir.path, 'revision.abook');
      final source = book.id,
          hash = _hash!,
          root = library.root.path,
          changes = count;
      final space = await library.freeBytes(), cues = merged;
      await _package(root, source, id, hash, cues, changes, path, space);
      final installed = await library.importPackage(
        path,
        expectedBookId: id,
        beforeCommit: () async {
          if (await RemoteLibrary.manifestHash(book) != hash) {
            throw const FormatException('Source edition changed.');
          }
        },
      );
      return installed;
    } finally {
      await dir.delete(recursive: true);
    }
  }

  Future<void> clearSaved() async {
    final f = _file;
    if (f != null && await f.exists()) await f.delete();
  }
}

Future<void> _package(
  String root,
  String source,
  String id,
  String hash,
  List<BookCue> cues,
  int changes,
  String path,
  int free,
) => Isolate.run(() async {
  final edition = await inspectLocalEdition(root, source, hash);
  if (edition.bytes * 2 + importReserveBytes > free) {
    throw const FormatException(
      'Free space for the portable copy and the installed edition first.',
    );
  }
  final doc = jsonDecode(utf8.decode(edition.manifest)) as Map<String, dynamic>;
  doc['id'] = id;
  doc['cues'] = [for (final c in cues) c.encode()];
  doc['alignment'] = {
    'engine': 'corrected',
    'parent': source,
    'parentHash': hash,
    'changedChapters': changes,
    'warnings': ['Edited locally. Check a sample before sharing this edition.'],
  };
  await writePortableBook(File(path), doc, edition.assets);
});
