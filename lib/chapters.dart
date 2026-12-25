import 'book.dart';
import 'timeline.dart';

class ReaderChapter {
  const ReaderChapter(this.title, this.block, this.first);
  final String title;
  final int block;
  final BookCue? first;
}

/// A section can span several recordings. Its first aligned word is the only
/// reliable seek target. Sections without cues remain navigable as text.
class ChapterIndex {
  final blocks = <String, int>{};
  final _byBlock = <int>[];
  final _ordered = <int>[];
  late final List<ReaderChapter> entries;

  ChapterIndex(ReaderBook book) {
    final starts = <int>[];
    for (var i = 0; i < book.blocks.length; i++) {
      final b = book.blocks[i];
      blocks[b.id] = i;
      if (i == 0 || b.chapter.trim() != book.blocks[i - 1].chapter.trim()) {
        starts.add(i);
      }
      _byBlock.add(starts.length - 1);
    }
    final first = List<BookCue?>.filled(starts.length, null);
    for (final cue in book.cues) {
      final block = blocks[cue.blockId];
      if (block == null) continue;
      final index = _byBlock[block];
      if (first[index] != null) continue;
      first[index] = cue;
      _ordered.add(index);
    }
    entries = List.generate(starts.length, (index) {
      final title = book.blocks[starts[index]].chapter.trim();
      return ReaderChapter(
        title.isEmpty
            ? (index == 0 ? 'Beginning' : 'Section ${index + 1}')
            : title,
        starts[index],
        first[index],
      );
    }, growable: false);
  }

  int forBlock(int block) => _byBlock.elementAtOrNull(block) ?? 0;
  int? forAudio(int track, int positionMs) {
    var low = 0, high = _ordered.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      final cue = entries[_ordered[middle]].first!;
      if (cue.track < track ||
          (cue.track == track && cue.startMs <= positionMs)) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low == 0 ? null : _ordered[low - 1];
  }

  /// Recompute only when a decoder supplies an updated duration.
  List<ChapterSpan?> spans(BookTimeline timeline) {
    final out = List<ChapterSpan?>.filled(entries.length, null);
    int? end = timeline.totalMs;
    for (final index in _ordered.reversed) {
      final cue = entries[index].first!;
      final start = timeline.positionMs(cue.track, cue.startMs);
      if (start != null && end != null && end > start) {
        out[index] = ChapterSpan(start, end);
      }
      end = start;
    }
    return out;
  }

  List<int> matching(String query) {
    final terms = query.trim().toLowerCase().split(RegExp(r'\s+'));
    return [
      for (var i = 0; i < entries.length; i++)
        if (terms.every(
          (term) =>
              term == '${i + 1}' ||
              entries[i].title.toLowerCase().contains(term),
        ))
          i,
    ];
  }
}

class ChapterSpan {
  const ChapterSpan(this.start, this.end);
  final int start, end;
  int get duration => end - start;
  int elapsed(int absolute) => (absolute - start).clamp(0, duration);
  int absolute(int elapsed) => start + elapsed.clamp(0, duration);
  int listeningMsLeft(int absolute, double speed) =>
      ((duration - elapsed(absolute)) / speed).ceil();
}
