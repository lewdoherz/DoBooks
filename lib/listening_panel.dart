import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'listening.dart';
import 'listening_goal.dart';
import 'unified_shelf.dart';
import 'timeline.dart';

Future<void> showListening(
  BuildContext context,
  ListeningLog log,
  List<ShelfItem> books, {
  ShelfItem? current,
}) async {
  await log.load();
  await log.flush();
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ListeningPage(log: log, books: books, current: current),
    ),
  );
}

class ListeningPage extends StatelessWidget {
  const ListeningPage({
    super.key,
    required this.log,
    required this.books,
    this.current,
  });
  final ListeningLog log;
  final List<ShelfItem> books;
  final ShelfItem? current;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final now = DateTime.now();
    final days = List.generate(7, (i) => calendarDay(now, 6 - i));
    final minutes = days.map((day) => log.day(day)).toList();
    final week = minutes.fold<int>(0, (a, b) => a + b);
    final previous = List.generate(
      7,
      (i) => log.day(calendarDay(now, 13 - i)),
    ).fold<int>(0, (sum, day) => sum + day);
    final difference = week - previous;
    final book = current;
    final left = book == null
        ? null
        : BookTimeline(book.durations ?? [])
              .remainingMs(book.progress.track, book.progress.positionMs);
    final peak = minutes.fold<int>(1, (a, b) => a > b ? a : b);
    final totals = log.totals();
    final lifetime = totals.values.fold<int>(0, (a, b) => a + b);
    final available = {
      for (final book in books) listeningKey(book.id): book,
      // A null-aware value still evaluates the key, which also needs the book.
      // ignore: use_null_aware_elements
      if (current case final book?) listeningKey(book.id): book,
    };
    final ranked =
        totals.entries.where((e) => available.containsKey(e.key)).toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    const labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final accent = colors.primary;
    Widget metric(String name, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          style: theme.textTheme.labelMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontFamily: 'ReaderSerif',
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: accent,
          ),
        ),
      ],
    );
    Widget bar(int i) {
      final value = minutes[i], isToday = i == 6;
      final time = listeningDuration(value);
      final label = labels[days[i].weekday - 1];
      return Expanded(
        child: Tooltip(
          message: time,
          child: Semantics(
            label: '$label, $time',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                children: [
                  SizedBox(
                    height: 22,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        value == 0
                            ? ''
                            : value < 60000
                            ? '<1m'
                            : '${value ~/ 60000}m',
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 100,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        width: 27,
                        height: 4 + 96 * value / peak,
                        decoration: BoxDecoration(
                          color: value == 0
                              ? colors.outlineVariant
                              : isToday
                              ? accent
                              : accent.withValues(alpha: .55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: isToday ? accent : colors.onSurfaceVariant,
                        fontWeight: isToday ? FontWeight.bold : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Listening statistics')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 36),
              itemCount: ranked.length + 2,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GoalSummary(log),
                      if (log.failed)
                        Text(
                          'Could not read or save listening time. Check your device storage.',
                          style: TextStyle(color: colors.error),
                        ),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(22),
                          color: Color.alphaBlend(
                            accent.withValues(alpha: .085),
                            colors.surface,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'LAST 7 DAYS',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: accent,
                                letterSpacing: 1.6,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              listeningDuration(week),
                              style: const TextStyle(
                                fontFamily: 'ReaderSerif',
                                fontWeight: FontWeight.bold,
                                fontSize: 34,
                              ),
                            ),
                            if (previous > 0)
                              Text(
                                difference.abs() < 1000
                                    ? 'About the same as the previous 7 days'
                                    : '${listeningDuration(difference.abs())} ${difference > 0 ? "more" : "less"} than the previous 7 days',
                                style: theme.textTheme.bodySmall,
                              ),
                            const SizedBox(height: 16),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [for (var i = 0; i < 7; i++) bar(i)],
                            ),
                            const Divider(height: 36),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: 22,
                              runSpacing: 14,
                              children: [
                                metric(
                                  'Today',
                                  listeningDuration(minutes.last),
                                ),
                                metric(
                                  'Day streak',
                                  log.streak(now).toString(),
                                ),
                                metric('All time', listeningDuration(lifetime)),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 22),
                      if (current != null) ...[
                        Text('This book', style: theme.textTheme.titleMedium),
                        Text(
                          '${current!.title} · ${listeningDuration(totals[listeningKey(current!.id)] ?? 0)}',
                          style: theme.textTheme.bodyLarge,
                        ),
                        if (left != null && left > 0)
                          Text(
                            'About ${listeningDuration((left / current!.progress.speed).round())} left at ${current!.progress.speed}×',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        const SizedBox(height: 16),
                      ],
                      Text('On your shelf', style: theme.textTheme.titleLarge),
                      if (ranked.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 10),
                          child: Text(
                            'Play a book to start recording listening time.',
                          ),
                        ),
                    ],
                  );
                }
                if (index == ranked.length + 1) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Text(
                      'Listening time includes replays and excludes pauses and skips. Synced totals include matching books on paired devices.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  );
                }
                final entry = ranked[index - 1], book = available[entry.key]!;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 46,
                        height: 66,
                        child: FittedBox(child: ShelfCover(book: book)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              book.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                            Text(
                              listeningDuration(entry.value),
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              value: entry.value / ranked.first.value,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
