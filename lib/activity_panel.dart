import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'listening.dart';
import 'listening_goal.dart';
import 'listening_panel.dart';
import 'unified_shelf.dart';

Future<void> showActivity(
  BuildContext context,
  ListeningLog log,
  List<ShelfItem> shelf,
) async {
  await log.load();
  await log.flush();
  if (!context.mounted) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => ActivityPage(log: log, books: shelf),
    ),
  );
}

extension ActivityLabels on ActivityKind {
  String get label => switch (this) {
    ActivityKind.combined => 'Combined',
    ActivityKind.reading => 'Reading',
    ActivityKind.listening => 'Listening',
  };
}

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, required this.log, required this.books});
  final ListeningLog log;
  final List<ShelfItem> books;
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  ActivityKind _kind = ActivityKind.combined;
  DateTime? _selectedDay;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.log,
    builder: (context, _) => _body(context),
  );

  Widget _body(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme;
    final log = widget.log;
    final now = DateTime.now();
    final today = calendarDay(now);
    final goal = log.target(_kind);
    final minutes = log.activityDay(now, _kind);
    final streak = log.activityStreak(now, _kind);
    final total = log.activity();
    final week = log.activity(first: calendarDay(now, 6), last: today);
    final month = log.activity(
      first: DateTime(now.year, now.month),
      last: today,
    );
    final year = log.activity(first: DateTime(now.year), last: today);
    final read = week.text.solo,
        along = week.text.along,
        audio = math.max(0, week.listening - along);
    final byBook = <({ShelfItem book, int ms})>[];
    final finishes = <({ShelfItem book, int time})>[];
    final seen = <String>{};
    final bookActivity = log.activityByBook(_kind);
    for (final book in widget.books) {
      final key = listeningKey(book.id);
      if (!seen.add(key)) continue;
      final time = bookActivity[key] ?? 0;
      if (time > 0) byBook.add((book: book, ms: time));
      for (final when in book.plan.completions) {
        finishes.add((book: book, time: when));
      }
    }
    byBook.sort((a, b) => b.ms.compareTo(a.ms));
    finishes.sort((a, b) => b.time.compareTo(a.time));
    final local = MaterialLocalizations.of(context);
    final accent = _kind == ActivityKind.reading ? c.tertiary : c.primary;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: c.onSurfaceVariant,
    );
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Text(
        text,
        style: theme.textTheme.titleLarge?.copyWith(
          fontFamily: 'ReaderSerif',
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    Widget stat(String label, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: style),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontFamily: 'ReaderSerif',
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
    Widget card(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(accent.withValues(alpha: .06), c.surface),
        border: Border.all(color: accent.withValues(alpha: .14)),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Padding(padding: const EdgeInsets.all(18), child: child),
    );
    final goalPanel = card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              GoalRing(log, kind: _kind, size: 54),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      goal > 0 && minutes >= goal * 60000
                          ? 'Goal reached'
                          : 'Today',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: accent,
                      ),
                    ),
                    Text(
                      goal == 0
                          ? listeningDuration(minutes)
                          : '${minutes ~/ 60000} / $goal min',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontFamily: 'ReaderSerif',
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: goal == 0
                    ? 'Set ${_kind.name} goal'
                    : 'Edit ${_kind.name} goal',
                icon: Icon(
                  goal == 0
                      ? Icons.add_circle_outline_rounded
                      : Icons.edit_outlined,
                ),
                onPressed: () => editListeningGoal(context, log, kind: _kind),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, box) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final columns = box.maxWidth > 465 * scale
                  ? 4
                  : box.maxWidth < 195 * scale
                  ? 1
                  : 2;
              return Wrap(
                runSpacing: 12,
                children: [
                  for (final entry in [
                    ('Last 7 days', week),
                    ('This month', month),
                    ('This year', year),
                    ('All time', total),
                  ])
                    SizedBox(
                      width: box.maxWidth / columns,
                      child: stat(
                        entry.$1,
                        listeningDuration(entry.$2.forKind(_kind)),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 18,
            runSpacing: 5,
            children: [
              Text(
                '$streak-day streak',
                style: theme.textTheme.labelLarge?.copyWith(color: accent),
              ),
              if (total.wpm != null)
                Text(
                  '${total.wpm} words/min',
                  style: theme.textTheme.labelLarge,
                ),
              Text(
                '${finishes.length} finishes',
                style: theme.textTheme.labelLarge,
              ),
            ],
          ),
          if (log.goalChangedElsewhere(_kind))
            const Text(
              'The goal changed on another device. You can edit it again here.',
            ),
          if (log.failed)
            Text(
              'Activity could not be saved. Check local storage.',
              style: TextStyle(color: c.error),
            ),
        ],
      ),
    );
    final stamp = _selectedDay ?? today;
    final sync = log.status == ListeningStatus.cached
        ? 'Saved offline · sync will retry'
        : log.status == ListeningStatus.synced &&
              (_kind == ActivityKind.listening || log.sharedReading)
        ? log.goalPending(_kind)
              ? 'Goal waiting to sync'
              : 'Synced across devices'
        : 'Saved on this device';
    final split = [
      ('Reading', read, c.tertiary),
      ('Read & Listen', along, c.secondary),
      ('Listening', audio, c.primary),
    ];
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final k in ActivityKind.values)
              ChoiceChip(
                showCheckmark: false,
                label: Text(k.label),
                selected: _kind == k,
                onSelected: (_) => setState(() => _kind = k),
              ),
          ],
        ),
        const SizedBox(height: 10),
        goalPanel,
        const SizedBox(height: 7),
        Text(sync, style: style),
        heading('Activity calendar'),
        _Calendar(
          log: log,
          kind: _kind,
          today: today,
          selected: _selectedDay,
          select: (date) => setState(() => _selectedDay = date),
        ),
        const SizedBox(height: 8),
        Text(
          '${local.formatMediumDate(stamp)}  ·  ${listeningDuration(log.activityDay(stamp, _kind))}',
          style: theme.textTheme.labelLarge?.copyWith(color: accent),
        ),
        if (_kind == ActivityKind.combined) ...[
          heading('How you spent the week'),
          if (read + audio + along > 0)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: [
                  for (final item in split)
                    if (item.$2 > 0)
                      Expanded(
                        flex: item.$2,
                        child: Container(height: 11, color: item.$3),
                      ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              for (final item in split)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 9, color: item.$3),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '${item.$1} · ${listeningDuration(item.$2)}',
                        style: style,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Text(
          'Read & Listen counts toward both individual goals and once toward Combined. Quiet reading pauses after two minutes without interaction.',
          style: style,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: log.summaries,
          title: const Text('End-of-session summary'),
          subtitle: const Text('After a minute in Read mode on this device'),
          onChanged: log.setSummaries,
        ),
        if (finishes.isNotEmpty) heading('Finished books'),
      ],
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Activity'),
        actions: [
          IconButton(
            tooltip: 'Listening statistics',
            onPressed: () => showListening(context, log, widget.books),
            icon: const Icon(Icons.headphones_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
              itemCount: finishes.length + byBook.length + 2,
              itemBuilder: (context, index) {
                if (index == 0) return header;
                if (index <= finishes.length) {
                  final completion = finishes[index - 1];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.done_all_rounded, color: accent),
                    title: Text(
                      completion.book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      local.formatFullDate(
                        DateTime.fromMillisecondsSinceEpoch(completion.time),
                      ),
                    ),
                  );
                }
                if (index == finishes.length + 1) {
                  return heading(
                    byBook.isEmpty ? 'No activity yet' : 'All time by book',
                  );
                }
                final entry = byBook[index - finishes.length - 2];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 36,
                    height: 50,
                    child: FittedBox(child: ShelfCover(book: entry.book)),
                  ),
                  title: Text(
                    entry.book.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(listeningDuration(entry.ms)),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Calendar extends StatelessWidget {
  const _Calendar({
    required this.log,
    required this.kind,
    required this.today,
    required this.selected,
    required this.select,
  });
  final ListeningLog log;
  final ActivityKind kind;
  final DateTime today;
  final DateTime? selected;
  final ValueChanged<DateTime> select;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final theme = Theme.of(context), c = theme.colorScheme;
      final weeks = ((box.maxWidth - 34) / 21).floor().clamp(7, 26);
      final days = List.generate(
        weeks * 7,
        (i) => calendarDay(today, weeks * 7 - i - 1 - (7 - today.weekday)),
      );
      final times = [for (final day in days) log.activityDay(day, kind)];
      final goal = log.target(kind);
      final scale = goal > 0 ? goal * 60000 : times.fold<int>(60000, math.max);
      final accent = kind == ActivityKind.reading ? c.tertiary : c.primary;
      final labels = MaterialLocalizations.of(context);
      Widget square(int i) {
        final date = days[i];
        if (date.isAfter(today)) return const SizedBox.shrink();
        final label =
            '${labels.formatMediumDate(date)} · ${listeningDuration(times[i])}';
        final chosen = DateUtils.isSameDay(date, selected ?? today);
        return Tooltip(
          message: label,
          child: Semantics(
            button: true,
            selected: chosen,
            child: InkWell(
              onTap: () => select(date),
              child: Container(
                margin: const EdgeInsets.all(1.7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  color: times[i] == 0
                      ? c.surfaceContainerHighest
                      : Color.alphaBlend(
                          accent.withValues(
                            alpha: .2 + .8 * (times[i] / scale).clamp(0, 1),
                          ),
                          c.surface,
                        ),
                  border: chosen
                      ? Border.all(color: c.onSurface, width: 1.7)
                      : null,
                ),
              ),
            ),
          ),
        );
      }

      return Column(
        children: [
          for (var row = 0; row < 7; row++)
            Row(
              children: [
                SizedBox(
                  width: 30,
                  child: Text(
                    row.isEven ? labels.narrowWeekdays[(row + 1) % 7] : '',
                    style: theme.textTheme.labelSmall,
                  ),
                ),
                for (var week = 0; week < weeks; week++)
                  Expanded(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: square(week * 7 + row),
                    ),
                  ),
              ],
            ),
        ],
      );
    },
  );
}
