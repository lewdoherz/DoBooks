import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/reading_navigation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  BookCue cue(String id, int offset, int track, int ms) => BookCue(
    track: track,
    startMs: ms,
    endMs: ms + 350,
    blockId: id,
    start: offset,
    end: offset + 4,
  );
  final book = ReaderBook(
    id: 'repeat',
    title: 'Passages',
    author: '',
    directory: '',
    blocks: [
      for (final id in ['a', 'b'])
        BookBlock(
          id: id,
          chapter: 'One',
          kind: 'p',
          runs: const [BookRun(text: '😀 Wait here. Wait again.')],
        ),
    ],
    tracks: const [
      AudioTrack(path: 'one', title: 'One', durationMs: 7000),
      AudioTrack(path: 'two', title: 'Two', durationMs: 8000),
    ],
    cues: [
      cue('a', 3, 0, 400),
      cue('a', 8, 0, 900),
      cue('a', 14, 0, 3000),
      cue('b', 3, 1, 600),
    ],
    alignment: const {},
  );
  final n = ReadingNavigation(book);
  test('selection is scoped to the original block and UTF-16 range', () {
    expect(n.selected('a', 14, 18), book.cues[2]);
    expect(n.selected('b', 3, 7), book.cues[3]);
    expect(n.selected('b', 8, 12), isNull);
    expect(n.selected('a', 12, 14), isNull);
    expect(n.selected('a', 5, 5), isNull);
  });
  test('sentence stepping skips intervening words and crosses tracks', () {
    expect(n.step(0, 0, forward: false), isNull);
    expect(n.step(0, 420, forward: true), book.cues[2]);
    expect(n.step(0, 3100, forward: true), book.cues[3]);
    expect(n.step(1, 600, forward: false), book.cues[2]);
    expect(n.step(1, 2200, forward: false), book.cues[3]);
    expect(n.step(1, 600, forward: true), isNull);
  });
}
