import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_search.dart';
import 'package:audiosubs_reader/reading_navigation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';

void main() {
  test(
    'Finds literal quotes and UTF-16 offsets across runs and paragraphs',
    () {
      final book = chaptersFixture();
      book.blocks[0] = BookBlock(
        id: 'p0',
        chapter: '',
        kind: 'p',
        runs: const [
          BookRun(text: '🌿 “It’s  (a+b) '),
          BookRun(text: 'RIVER.”', italic: true),
        ],
      );
      final index = BookSearch(book);
      final result = index.find('"it\'s (a+b) river."  Page 1').single;
      expect(result.first, 0);
      expect(result.start, 3);
      expect(result.last, 1);
      expect(result.end, 6);
      expect(index.snippet(result).$2, '“It’s (a+b) RIVER.” Page 1');
      expect(result.audio(book, ReadingNavigation(book))!.first.startMs, 2000);
      expect(index.find('.*'), isEmpty);
      expect(index.find('   '), isEmpty);
      expect(
        index.find('River').first.audio(book, ReadingNavigation(book)),
        isNull,
      );
    },
  );
  test('Repeated hits use only overlapping cues and can cross audio files', () {
    final book = chaptersFixture(), session = SearchSession(book);
    final navigation = ReadingNavigation(book);
    session.search('Page');
    expect(session.hits.length, 7);
    final span = session.hits[2].audio(book, navigation)!;
    expect(span.first.track, 0);
    expect(span.first.startMs, 4000);
    expect(span.last.track, 1);
    expect(span.reached(1, 699), isFalse);
    expect(span.reached(1, 700), isTrue);
    expect(session.hits[3].audio(book, navigation), isNull);
    expect(session.hits[4].audio(book, navigation)!.first.startMs, 1000);
    session.search('boat');
    expect(
      session.hits.every((h) => h.audio(book, navigation) == null),
      isTrue,
    );
  });
  test('Common matches page without truncating or mixing searches', () {
    final book = chaptersFixture();
    book.blocks[0] = BookBlock(
      id: 'p0',
      chapter: '',
      kind: 'p',
      runs: [BookRun(text: 'αβ ' * 181)],
    );
    final index = SearchSession(book)..search('ΑΒ');
    expect(index.hits.length, 75);
    expect(index.more, isTrue);
    index.load();
    expect(index.hits.length, 150);
    index.load();
    expect(index.hits.length, 181);
    expect(index.more, isFalse);
    final exact = chaptersFixture();
    exact.blocks[0] = BookBlock(
      id: 'p0',
      chapter: '',
      kind: 'p',
      runs: [BookRun(text: 'echo ' * 75)],
    );
    final page = SearchSession(exact)..search('echo');
    expect(page.hits.length, 75);
    expect(page.more, isFalse);
    index.search('page 1');
    expect(index.hits.single.first, 1);
    index.search('');
    expect(index.hits, isEmpty);
  });
}
