// Run with flutter test -r expanded tool/shelf_benchmark_test.dart
// Synthetic metadata only. Median times are comparative, never pass/fail gates.
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

List<ShelfItem> catalog(int count) => List.generate(count, (i) {
  final volume = i % 47 == 46 ? i - 1 : i;
  return ShelfItem(
    local: ReaderBook(
      id: 'work_$i',
      title:
          'Book ${volume * 2371 % count} — ${volume.isEven ? "Mañana" : "Moonrise"}',
      author: 'Author ${volume % 331}',
      directory: '',
      blocks: const [],
      tracks: const [
        AudioTrack(path: 'one.m4b', title: 'One', durationMs: 300000),
      ],
      cues: const [],
      alignment: const {},
    ),
  );
});

void main() {
  test('measure catalog filtering, duplicate detection and related editions', () {
    for (final size in [1000, 10000]) {
      var books = catalog(size);
      final expected = size ~/ 47 * 2;
      int sort() => ShelfItem.filter(
        books,
        '',
        ShelfFilter.all,
        ShelfSort.recent,
        null,
      ).length;
      int query() => ShelfItem.filter(
        books,
        'moonrise author 19',
        ShelfFilter.all,
        ShelfSort.author,
        null,
      ).length;
      int duplicates() => ShelfItem.duplicateItems(books).length;
      int suggested() => books
          .where((b) => b != books.first && Editions.suggested(books.first, b))
          .length;
      final tasks = {
        'sort': sort,
        'query': query,
        'duplicates': duplicates,
        'suggested': suggested,
      };
      for (final task in tasks.entries) {
        final cold = Stopwatch()..start();
        final count = task.value();
        cold.stop();
        if (task.key == 'duplicates') expect(count, expected);
        if (task.key == 'query') expect(count, size == 1000 ? 39 : 402);
        if (task.key == 'sort') expect(count, size);
        final samples = <int>[];
        for (int repeat = 0; repeat < 9; repeat++) {
          final sw = Stopwatch()..start();
          final n = task.value();
          sw.stop();
          expect(n, count);
          samples.add(sw.elapsedMicroseconds);
        }
        samples.sort();
        // ignore: avoid_print
        print(
          '$size ${task.key} count=$count first=${cold.elapsedMicroseconds} median=${samples[4]} us',
        );
      }
      // Measure each first use on its own set of rows as well. Do not
      // charge fixture construction to the search or reuse sort labels.
      for (final operation in ['query', 'duplicates']) {
        final samples = <int>[];
        for (var i = 0; i < 5; i++) {
          books = catalog(size);
          final sw = Stopwatch()..start();
          final count = tasks[operation]!();
          sw.stop();
          expect(
            count,
            operation == 'duplicates'
                ? expected
                : size == 1000
                ? 39
                : 402,
          );
          samples.add(sw.elapsedMicroseconds);
        }
        samples.sort();
        // ignore: avoid_print
        print('$size $operation fresh median=${samples[2]} us');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
