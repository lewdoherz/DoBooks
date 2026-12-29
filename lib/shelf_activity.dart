import 'package:flutter/material.dart';

import 'book.dart';
import 'listening.dart';
import 'listening_goal.dart';
import 'unified_shelf.dart';

/// Compact shortcuts shared by Bookshelf and Reading desk.
class ShelfActivity extends StatelessWidget {
  const ShelfActivity({
    super.key,
    required this.books,
    required this.log,
    required this.onHistory,
    required this.onOffline,
  });
  final List<ShelfItem> books;
  final ListeningLog log;
  final VoidCallback? onHistory, onOffline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) {
      final theme = Theme.of(context), colors = theme.colorScheme;
      final kind = log.target(ActivityKind.combined) > 0
          ? ActivityKind.combined
          : log.target(ActivityKind.reading) > 0
          ? ActivityKind.reading
          : log.goal > 0
          ? ActivityKind.listening
          : ActivityKind.combined;
      final target = log.target(kind);
      final now = DateTime.now(), ms = log.activityDay(now, kind);
      final ready = books.where((b) => b.readableOffline).length;
      final textOnly = books.any((b) => b.local == null && b.ebookOffline);
      final done = target > 0 && ms >= target * 60000;
      final large = MediaQuery.sizeOf(context).width >= 740;
      final ink = colors.primary;
      final active = target > 0;
      final goalText = active
          ? '${ms ~/ 60000} / $target min'
          : listeningDuration(ms);
      final week = List.generate(
        7,
        (i) => log.activityDay(calendarDay(now, 6 - i), kind),
      );
      final peak = week.fold<int>(1, (a, b) => a > b ? a : b);
      Widget cell({
        required String title,
        required String caption,
        required Color accent,
        required Widget leading,
        required VoidCallback? action,
        Widget? tail,
      }) => Material(
        color: Color.alphaBlend(accent.withValues(alpha: .055), colors.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: accent.withValues(alpha: .16)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: action,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: large ? 18 : 9,
              vertical: large ? 12 : 9,
            ),
            child: Row(
              children: [
                leading,
                SizedBox(width: large ? 16 : 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        caption,
                        style: TextStyle(
                          color: accent,
                          fontSize: large ? 20 : 15,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'ReaderSerif',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                ?tail,
                if (large) ...[
                  const SizedBox(width: 16),
                  Icon(Icons.chevron_right_rounded, color: accent, size: 20),
                ],
              ],
            ),
          ),
        ),
      );
      final today = cell(
        title: done
            ? 'Goal reached'
            : active
            ? switch (kind) {
                ActivityKind.combined => 'Daily goal',
                ActivityKind.reading => 'Reading goal',
                ActivityKind.listening => 'Listening goal',
              }
            : 'Activity today',
        caption: goalText,
        accent: ink,
        leading: GoalRing(log, kind: kind, size: large ? 40 : 29),
        action: onHistory,
        tail: large && MediaQuery.textScalerOf(context).scale(14) <= 17
            ? Tooltip(
                message:
                    'Last 7 days · ${listeningDuration(week.reduce((a, b) => a + b))}',
                child: ExcludeSemantics(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final (index, time) in week.indexed)
                        SizedBox(
                          width: 17,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 4 + 21 * time / peak,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(4),
                                  color: ink.withValues(
                                    alpha: index == 6
                                        ? 1
                                        : time == 0
                                        ? .13
                                        : .42,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                MaterialLocalizations.of(context)
                                    .narrowWeekdays[calendarDay(
                                      now,
                                      6 - index,
                                    ).weekday %
                                    7],
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: index == 6
                                      ? ink
                                      : colors.onSurfaceVariant,
                                  fontWeight: index == 6
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              )
            : null,
      );
      final offline = cell(
        title: 'Offline library',
        accent: colors.tertiary,
        caption: textOnly
            ? '$ready of ${books.length} readable'
            : '$ready of ${books.length} ready',
        leading: Icon(
          Icons.offline_pin_outlined,
          size: large ? 36 : 27,
          color: colors.tertiary,
        ),
        action: onOffline,
        tail:
            MediaQuery.sizeOf(context).width < 1050 ||
                MediaQuery.textScalerOf(context).scale(14) > 17
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final f in BookFormat.values)
                    if (books.any((b) => b.readableOffline && b.format == f))
                      Tooltip(
                        message: '${f.label} offline',
                        child: Padding(
                          padding: const EdgeInsets.only(left: 14),
                          child: Row(
                            children: [
                              Icon(
                                switch (f) {
                                  BookFormat.paired =>
                                    Icons.library_music_outlined,
                                  BookFormat.ebook =>
                                    Icons.auto_stories_outlined,
                                  BookFormat.audiobook =>
                                    Icons.headphones_rounded,
                                },
                                color: colors.tertiary,
                                size: 18,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                books
                                    .where(
                                      (b) => b.readableOffline && b.format == f,
                                    )
                                    .length
                                    .toString(),
                                style: theme.textTheme.labelLarge,
                              ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
      );
      return LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth < 270 ||
              MediaQuery.textScalerOf(context).scale(14) > 19) {
            return Column(spacing: 8, children: [today, offline]);
          }
          return Row(
            spacing: large ? 14 : 8,
            children: [
              Expanded(child: today),
              Expanded(child: offline),
            ],
          );
        },
      );
    },
  );
}
