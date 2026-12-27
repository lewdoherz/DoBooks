import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'reading_plan.dart';
import 'timeline.dart';
import 'unified_shelf.dart';

enum BrowseKind {
  series('Series'),
  author('Authors'),
  narrator('Narrators'),
  smart('Smart collections');

  final String label;
  const BrowseKind(this.label);
}

enum SmartShelf {
  continuing('Continue reading', 'Books currently in progress'),
  recent('Recently added', 'First seen on this device in the last 30 days'),
  want('Want to read', 'Saved for another day'),
  offline('Available offline', 'Ready without a connection'),
  unfinished('Unfinished series', 'Remaining books in series you’ve started'),
  finished('Recently finished', 'Finished in the last 30 days'),
  rated('Highly rated', 'Four or five stars'),
  short('Short listens', 'Unfinished books up to four hours long');

  final String label, description;
  const SmartShelf(this.label, this.description);
}

String _normal(String text) => text.trim().toLowerCase();
String _edition(ShelfItem b) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          b.id,
          b.source?.entry.syncManifest ?? b.source?.entry.revision ?? 'local',
        ]),
      ),
    )
    .toString();

/// First sight on this device, independent of the current sort and playback date.
class ShelfDates {
  ShelfDates(Directory root)
    : file = File(p.join(root.parent.path, 'shelf-dates.json'));
  final File file;
  Map<String, int>? _dates;
  Future<void> _pending = Future.value();
  Future<void> observe(List<ShelfItem> books, {DateTime? now}) {
    final time = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return _pending = _pending
        .then((_) async {
          if (_dates == null) {
            final prior = <String, int>{};
            if (await file.exists() && await file.length() < 4194304) {
              final raw = jsonDecode(await file.readAsString());
              if (raw is Map<String, dynamic>) {
                for (final pair in raw.entries) {
                  if (pair.value is int) prior[pair.key] = pair.value;
                }
              }
            }
            _dates = prior;
          }
          final dates = _dates!;
          var changed = false;
          if (books.every((b) => b.addedAt != 0)) return;
          for (final b in books) {
            final key = _edition(b);
            if (!dates.containsKey(key)) {
              final local = b.local;
              var date = time;
              if (local != null) {
                final fallback = sha256
                    .convert(utf8.encode(jsonEncode([b.id, 'local'])))
                    .toString();
                if (dates.containsKey(fallback)) {
                  date = dates[fallback]!;
                } else {
                  try {
                    date = (await File(
                      p.join(local.directory, 'book.json'),
                    ).lastModified()).millisecondsSinceEpoch;
                  } on FileSystemException {
                    // The observation time is the fallback for a missing manifest.
                  }
                }
              }
              dates[key] = date;
              changed = true;
            }
            b.addedAt = dates[key]!;
          }
          if (changed) {
            final tmp = File('${file.path}.tmp');
            await tmp.writeAsString(jsonEncode(dates), flush: true);
            await tmp.rename(file.path);
          }
        })
        .catchError((Object _) {
          /* Reading and browsing work without date history. */
        });
  }
}

class ShelfGroup {
  final BrowseKind kind;
  final String name;
  final List<ShelfItem> books;
  final SmartShelf? smart;
  ShelfGroup(this.kind, this.name, this.books, {this.smart});
  int get finished => books.where((b) => b.finished).length;
  int get offline => books.where((b) => b.local != null).length;
  int? get remaining {
    var ms = 0;
    for (final b in books.where((b) => !b.finished)) {
      final t = BookTimeline(b.durations ?? []);
      final left = t.remainingMs(b.progress.track, b.progress.positionMs);
      if (left == null) return null;
      ms += left;
    }
    return ms;
  }

  String get summary {
    final ms = remaining;
    return [
      '$finished of ${books.length} finished',
      if (ms != null && ms > 0) '${durationText(ms)} left',
      '$offline offline',
    ].join('   ·   ');
  }

  /// Flag gaps between whole volumes, never infer a missing prequel or sequel.
  String? get sequenceHint {
    if (kind != BrowseKind.series) return null;
    final numbers = books.map((b) => b.details.number).nonNulls.toList()
      ..sort();
    final issues = <String>[];
    if (numbers.length < books.length) {
      issues.add('Some books have no volume number');
    }
    if (numbers.toSet().length < numbers.length) {
      issues.add('Repeated volume numbers');
    }
    final whole = numbers
        .where((n) => n == n.floor())
        .map((n) => n.toInt())
        .toList();
    for (var i = 1; i < whole.length; i++) {
      if (whole[i] - whole[i - 1] > 1) {
        final a = whole[i - 1] + 1, b = whole[i] - 1;
        issues.add(
          a == b ? 'Volume $a is missing' : 'Volumes $a–$b are missing',
        );
        break;
      }
    }
    return issues.isEmpty ? null : issues.join('  ·  ');
  }

  ShelfItem? resume(UnifiedShelf shelf) {
    final eligible = books.where(shelf.eligibleNext);
    final reading = eligible.where(
      (b) => b.readingStatus == ReadingStatus.reading,
    );
    final current =
        reading.where((b) => b.key == shelf.recent).firstOrNull ??
        reading.firstOrNull;
    if (current != null) return current;
    if (kind != BrowseKind.series) return null;
    final pending = books.where((b) => !b.finished);
    final next = pending.firstOrNull;
    if (next == null ||
        !shelf.eligibleNext(next) ||
        next.details.number == null ||
        pending.skip(1).firstOrNull?.details.number == next.details.number) {
      return null;
    }
    return next;
  }
}

String durationText(int ms) {
  if (ms > 0 && ms < 60000) return '${(ms / 1000).ceil()} sec';
  final m = (ms / 60000).ceil();
  return m < 60
      ? '$m min'
      : m % 60 == 0
      ? '${m ~/ 60} h'
      : '${m ~/ 60} h ${m % 60} min';
}

List<ShelfGroup> catalog(UnifiedShelf shelf, BrowseKind kind, {DateTime? now}) {
  final books = shelf.items;
  if (kind == BrowseKind.smart) {
    final cutoff = (now ?? DateTime.now())
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    final started = books
        .where(
          (b) =>
              b.finished ||
              b.started ||
              b.readingStatus == ReadingStatus.reading,
        )
        .map((b) => _normal(b.details.series))
        .where((name) => name.isNotEmpty)
        .toSet();
    int last(ShelfItem b) => b.plan.completions.lastOrNull ?? 0;
    int? duration(ShelfItem b) => BookTimeline(b.durations ?? []).totalMs;
    List<ShelfItem> select(SmartShelf rule) {
      final list = books
          .where(
            (b) => switch (rule) {
              SmartShelf.continuing => b.readingStatus == ReadingStatus.reading,
              SmartShelf.recent => b.addedAt >= cutoff,
              SmartShelf.want => b.readingStatus == ReadingStatus.want,
              SmartShelf.offline => b.readableOffline,
              SmartShelf.unfinished =>
                !b.finished &&
                    b.readingStatus != ReadingStatus.abandoned &&
                    started.contains(_normal(b.details.series)),
              SmartShelf.finished => b.finished && last(b) >= cutoff,
              SmartShelf.rated => b.plan.rating >= 4,
              SmartShelf.short =>
                !b.finished &&
                    b.readingStatus != ReadingStatus.abandoned &&
                    (duration(b) ?? 14400001) <= 14400000,
            },
          )
          .toList();
      if (rule == SmartShelf.unfinished || rule == SmartShelf.continuing) {
        return ShelfItem.filter(
          list,
          '',
          ShelfFilter.all,
          rule == SmartShelf.unfinished ? ShelfSort.series : ShelfSort.recent,
          shelf.recent,
        );
      }
      list.sort((a, b) {
        final diff = switch (rule) {
          SmartShelf.recent => b.addedAt.compareTo(a.addedAt),
          SmartShelf.finished => last(b).compareTo(last(a)),
          SmartShelf.rated => b.plan.rating.compareTo(a.plan.rating),
          SmartShelf.short => duration(a)!.compareTo(duration(b)!),
          _ => 0,
        };
        return diff != 0 ? diff : _normal(a.title).compareTo(_normal(b.title));
      });
      return list;
    }

    return [
      for (final rule in SmartShelf.values)
        ShelfGroup(kind, rule.label, select(rule), smart: rule),
    ];
  }
  final groups = <String, ShelfGroup>{};
  for (final b in books) {
    final label = switch (kind) {
      BrowseKind.series => b.details.series,
      BrowseKind.author => b.author,
      BrowseKind.narrator => b.details.narrator,
      BrowseKind.smart => '',
    };
    if (label.trim().isEmpty) continue;
    groups
        .putIfAbsent(_normal(label), () => ShelfGroup(kind, label.trim(), []))
        .books
        .add(b);
  }
  final result = groups.values.toList()
    ..sort((a, b) => _normal(a.name).compareTo(_normal(b.name)));
  for (final g in result) {
    g.books.sort((a, b) {
      final order = _normal(a.details.series)
          .compareTo(_normal(b.details.series));
      if (order != 0) return order;
      final volume = (a.details.number ?? double.infinity).compareTo(
        b.details.number ?? double.infinity,
      );
      if (volume != 0) return volume;
      final diff = _normal(a.title).compareTo(_normal(b.title));
      return diff != 0 ? diff : a.key.compareTo(b.key);
    });
  }
  return result;
}
