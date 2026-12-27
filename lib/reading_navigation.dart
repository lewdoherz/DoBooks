import 'book.dart';
import 'passage_breaks.dart';

class CueSpan {
  const CueSpan(this.first, this.last);
  final BookCue first, last;
  bool reached(int track, int ms) =>
      track > last.track || (track == last.track && ms >= last.endMs);
}

/// Keep playback order for sentence stepping, and original UTF-16 offsets for
/// selections. Repeated text in different paragraphs must never collide.
class ReadingNavigation {
  ReadingNavigation(ReaderBook book) {
    final blocks = {for (final b in book.blocks) b.id: b};
    BookCue? previous;
    late PassageBreaks breaks;
    for (final cue in book.cues) {
      final block = blocks[cue.blockId];
      if (block == null) continue;
      (_byBlock[cue.blockId] ??= []).add(cue);
      final newBlock = previous == null || previous.blockId != cue.blockId;
      if (newBlock) breaks = PassageBreaks(block.text);
      if (newBlock ||
          previous.start > cue.start ||
          breaks.indexAt(previous.start) != breaks.indexAt(cue.start)) {
        _sentences.add(cue);
      }
      previous = cue;
    }
  }

  final _byBlock = <String, List<BookCue>>{};
  final _sentences = <BookCue>[];

  BookCue? selected(String block, int start, int end) {
    final cues = _byBlock[block];
    if (cues == null || start >= end) return null;
    for (final cue in cues) {
      if (cue.start < end && cue.end > start) return cue;
    }
    return null;
  }

  CueSpan? span(String block, int start, int end) {
    final cues = _byBlock[block];
    if (cues == null || start >= end) return null;
    BookCue? first, last;
    for (final cue in cues) {
      if (cue.start < end && cue.end > start) {
        first ??= cue;
        last = cue;
      }
    }
    return first == null ? null : CueSpan(first, last!);
  }

  BookCue? step(int track, int positionMs, {required bool forward}) {
    var low = 0;
    var high = _sentences.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      final cue = _sentences[mid];
      if (cue.track < track ||
          (cue.track == track && cue.startMs <= positionMs)) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (forward) return low == _sentences.length ? null : _sentences[low];
    if (low == 0) return null;
    final current = _sentences[low - 1];
    if (current.track < track || positionMs - current.startMs > 1500) {
      return current;
    }
    return low > 1 ? _sentences[low - 2] : null;
  }
}
