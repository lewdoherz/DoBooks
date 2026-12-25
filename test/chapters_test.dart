import 'package:audiosubs_reader/appearance.dart';

import 'chapter_fixtures.dart';

import 'package:audiosubs_reader/chapters.dart';
import 'package:audiosubs_reader/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Repeated section names and unaligned pages retain distinct reading targets', () {
    final index = ChapterIndex(chaptersFixture());
    expect(index.entries.length, 6);
    expect(index.entries.first.title, 'Beginning');
    expect(index.entries.last.first, isNull);
    expect(index.forBlock(2), 1);
    expect(index.entries[2].first, isNull);
    expect(index.matching(' BANK  riV '), [1, 4]);
    expect(index.matching('5 river'), [4]);
    expect(index.matching('missing'), isEmpty);
  });
  test(
    'Audio stays in its chapter across gaps and files, including exact joins',
    () {
      final index = ChapterIndex(chaptersFixture());
      expect(index.forAudio(0, 1999), isNull);
      expect(index.forAudio(0, 2000), 1);
      expect(index.forAudio(0, 9000), 1);
      expect(index.forAudio(1, 950), 1);
      expect(index.forAudio(1, 1000), 3);
      final clock = BookTimeline([10000, 10000]);
      final spans = index.spans(clock);
      expect(spans[2], isNull);
      final first = spans[1]!;
      expect(first.duration, 9000);
      expect(first.elapsed(10100), 8100);
      expect(first.listeningMsLeft(3000, 2), 4000);
      expect(clock.seek(first.absolute(8500))!.track, 1);
      expect(clock.seek(first.absolute(8500))!.positionMs, 500);
      expect(spans[3]!.duration, 6000);
      expect(spans[4]!.end, 20000);
      expect(
        index.spans(BookTimeline([0, 10000])).whereType<ChapterSpan>(),
        isEmpty,
      );
      expect(index.spans(BookTimeline([9000, 10000]))[1]!.duration, 8000);
    },
  );
  test(
    'Chapter timeline persists independently of the current playback file',
    () {
      const pref = ReaderPreferences(timelineMode: TimelineMode.chapter);
      expect(
        ReaderPreferences.fromJson(pref.toJson()).timelineMode,
        TimelineMode.chapter,
      );
    },
  );
}
