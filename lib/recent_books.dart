import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'listening.dart';
import 'reader_modes.dart';
import 'reading_session.dart';
import 'unified_shelf.dart';

class RecentBooks extends StatelessWidget {
  const RecentBooks({
    super.key,
    required this.log,
    required this.books,
    required this.open,
  });
  final ListeningLog log;
  final List<ShelfItem> books;
  final ValueChanged<ShelfItem>? open;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final items =
        books
            .where(
              (b) => !b.finished && !b.ambiguous && log.recent(b.id) != null,
            )
            .toList()
          ..sort(
            (a, b) => log.recent(b.id)!.at.compareTo(log.recent(a.id)!.at),
          );
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Recently active',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
              fontFamily: 'ReaderSerif',
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: MediaQuery.textScalerOf(context).scale(16) * 3 + 42,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length.clamp(0, 8),
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final book = items[i];
                final recent = log.recent(book.id)!;
                return Material(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: open == null ? null : () => open!(book),
                    child: SizedBox(
                      width: 226,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 46,
                              child: FittedBox(child: ShelfCover(book: book)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Flexible(
                                    child: Text(
                                      book.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            fontFamily: 'ReaderSerif',
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      Icon(
                                        recent.mode.icon,
                                        size: 15,
                                        color: colors.primary,
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          activityWhen(recent.at),
                                          style: theme.textTheme.bodySmall,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class DeskWeek extends StatelessWidget {
  const DeskWeek({super.key, required this.log, required this.open});
  final ListeningLog log;
  final VoidCallback? open;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) {
      final theme = Theme.of(context), colors = theme.colorScheme;
      final now = DateTime.now();
      final week = log.activity(first: calendarDay(now, 6), last: now);
      final total = week.forKind(ActivityKind.combined);
      final active = log.activityStreak(now, ActivityKind.combined);
      Widget segment(String label, Color ink, int ms) => Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Row(
          children: [
            Icon(Icons.circle, size: 8, color: ink),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(listeningDuration(ms), style: theme.textTheme.labelMedium),
          ],
        ),
      );
      final read = week.text.solo,
          both = week.text.along,
          listen = (week.listening - both).clamp(0, week.listening);
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: open,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(17, 16, 17, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Last 7 days',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                    ),
                    const Icon(Icons.arrow_outward_rounded, size: 17),
                  ],
                ),
                Text(
                  listeningDuration(total),
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (active > 0)
                  Text(
                    '$active-day streak',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      if (total == 0)
                        Expanded(
                          child: Container(
                            height: 7,
                            color: colors.outlineVariant,
                          ),
                        ),
                      for (final pair in [
                        (read, colors.tertiary),
                        (both, colors.secondary),
                        (listen, colors.primary),
                      ])
                        if (pair.$1 > 0)
                          Expanded(
                            flex: pair.$1,
                            child: Container(height: 7, color: pair.$2),
                          ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                segment('Reading', colors.tertiary, read),
                segment('Read & Listen', colors.secondary, both),
                segment('Listening', colors.primary, listen),
                const Divider(height: 24),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class CoverShelf extends StatelessWidget {
  const CoverShelf({
    super.key,
    required this.books,
    required this.select,
    this.recent = false,
  });
  final bool recent;
  final List<ShelfItem> books;
  final ValueChanged<ShelfItem>? select;
  @override
  Widget build(BuildContext context) {
    final items = recent
        ? (books.where((b) => b.addedAt > 0).toList()
                ..sort((a, b) => b.addedAt.compareTo(a.addedAt)))
              .take(8)
              .toList()
        : books.where((b) => b.details.favorite).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            recent ? 'Recently added' : 'Favorite books',
            style: t.textTheme.titleLarge?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 149 + MediaQuery.textScalerOf(context).scale(15) * 2.8,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 15),
              itemBuilder: (_, i) {
                final b = items[i];
                return SizedBox(
                  width: 99,
                  child: InkWell(
                    onTap: select == null ? null : () => select!(b),
                    borderRadius: BorderRadius.circular(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height: 136,
                          width: 96,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              FittedBox(child: ShelfCover(book: b)),
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: Tooltip(
                                  message: b.format.label,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: t.colorScheme.surface,
                                      borderRadius: BorderRadius.circular(9),
                                      boxShadow: [
                                        BoxShadow(
                                          color: t.colorScheme.shadow
                                              .withValues(alpha: .14),
                                          blurRadius: 5,
                                        ),
                                      ],
                                    ),
                                    padding: const EdgeInsets.all(5),
                                    child: Icon(
                                      !b.format.audio
                                          ? Icons.auto_stories_rounded
                                          : !b.format.text
                                          ? Icons.headphones_rounded
                                          : Icons.library_music_outlined,
                                      color: t.colorScheme.primary,
                                      size: 15,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 7),
                        Flexible(
                          child: Text(
                            b.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.textTheme.labelLarge,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
