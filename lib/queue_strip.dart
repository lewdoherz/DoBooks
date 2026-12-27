import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'unified_shelf.dart';

class QueueStrip extends StatelessWidget {
  const QueueStrip({
    super.key,
    required this.books,
    required this.open,
    required this.manage,
    this.suggestion = false,
  });
  final List<ShelfItem> books;
  final bool suggestion;
  final ValueChanged<ShelfItem>? open;
  final VoidCallback? manage;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  suggestion ? 'Next in series' : 'Up Next',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: manage,
                icon: const Icon(Icons.queue_music_rounded, size: 19),
                label: Text(suggestion ? 'Up Next' : 'Manage'),
              ),
            ],
          ),
          SizedBox(
            height: scale > 1.3 ? 148 : 110,
            child: LayoutBuilder(
              builder: (ctx, box) {
                final w = books.length == 1
                    ? box.maxWidth
                    : box.maxWidth >= 590
                    ? (box.maxWidth - 12) / 2
                    : box.maxWidth * .84;
                return ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: books.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (_, index) {
                    final b = books[index];
                    return SizedBox(
                      width: w,
                      child: Material(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(18),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: open == null ? null : () => open!(b),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: w < 260 ? 44 : 60,
                                  height: 86,
                                  child: FittedBox(child: ShelfCover(book: b)),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        suggestion
                                            ? b.details.seriesLabel
                                            : '${(index + 1).toString().padLeft(2, "0")}   ·   ${b.readingLabel}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: colors.primary,
                                              letterSpacing: .45,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        b.title,
                                        style: TextStyle(
                                          fontFamily: 'ReaderSerif',
                                          fontSize: w > 280 ? 17 : 15,
                                          height: 1.16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                        maxLines: scale > 1.35 ? 1 : 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (b.author.isNotEmpty &&
                                          scale < 1.7) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          b.author,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (w > 312)
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    color: colors.primary,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class CoverTile extends StatelessWidget {
  const CoverTile({
    super.key,
    required this.book,
    required this.open,
    required this.details,
    required this.queue,
    this.select,
    this.selected = false,
    this.selecting = false,
  });
  final ShelfItem book;
  final VoidCallback? open, details, queue, select;
  final bool selected, selecting;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: selected
          ? colors.primaryContainer.withValues(alpha: .65)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: selected
            ? BorderSide(color: colors.primary, width: 1.5)
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: selecting ? select : open,
        onLongPress: select ?? details,
        borderRadius: BorderRadius.circular(15),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: selecting ? 7 : 2,
            vertical: selecting ? 6 : 0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 6, 6, 10),
                      child: FittedBox(child: ShelfCover(book: book)),
                    ),
                    Positioned(
                      left: 5,
                      bottom: 7,
                      child: Tooltip(
                        message: book.location,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: colors.surface,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            book.local != null
                                ? book.source == null
                                      ? Icons.devices_rounded
                                      : Icons.offline_pin_rounded
                                : book.readableOffline
                                ? Icons.menu_book_rounded
                                : Icons.cloud_outlined,
                            size: 15,
                            color: colors.primary,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: selecting
                          ? IconButton.filledTonal(
                              tooltip: selected
                                  ? 'Deselect book'
                                  : 'Select for upload',
                              onPressed: select,
                              icon: Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                              ),
                            )
                          : IconButton.filledTonal(
                              icon: Icon(
                                book.queued
                                    ? Icons.playlist_add_check_rounded
                                    : Icons.playlist_add_rounded,
                              ),
                              tooltip: book.queued
                                  ? 'Remove from Up Next'
                                  : 'Add to Up Next',
                              style: IconButton.styleFrom(
                                backgroundColor: colors.surfaceContainerHigh,
                                foregroundColor: colors.primary,
                              ),
                              onPressed: queue,
                            ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 10, child: Center(child: ShelfMeter(book))),
              SizedBox(
                height: MediaQuery.textScalerOf(context).scale(16) * 2.4,
                child: Text(
                  book.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    height: 1.14,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                book.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Tooltip(
                    message: book.format.label,
                    child: Icon(
                      !book.format.audio
                          ? Icons.auto_stories_rounded
                          : !book.format.text
                          ? Icons.headphones_rounded
                          : Icons.library_music_outlined,
                      size: 15,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      book.readingLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.primary,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Book details',
                    child: InkWell(
                      onTap: details,
                      child: const Padding(
                        padding: EdgeInsets.all(5),
                        child: Icon(Icons.more_horiz_rounded, size: 19),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class QueueRail extends StatelessWidget {
  const QueueRail(this.strip, {super.key, this.activity, this.notebook});
  final Widget? notebook;
  final Widget? activity;
  final QueueStrip strip;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Container(
      width: (MediaQuery.sizeOf(context).width * .23)
          .clamp(246, 296)
          .toDouble(),
      margin: const EdgeInsets.fromLTRB(0, 16, 16, 16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        children: [
          ?activity,
          if (notebook != null &&
              MediaQuery.sizeOf(context).height >= 825 &&
              MediaQuery.textScalerOf(context).scale(14) <= 17)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
              child: notebook,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 6, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    strip.suggestion ? 'Next in series' : 'Up Next',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                      fontFamily: 'ReaderSerif',
                    ),
                  ),
                ),
                IconButton(
                  onPressed: strip.manage,
                  tooltip: 'Manage Up Next',
                  icon: Icon(Icons.queue_music_rounded, color: colors.primary),
                ),
              ],
            ),
          ),
          Expanded(
            child: strip.books.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Choose a book to read next.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: strip.books.length,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    separatorBuilder: (_, _) => Divider(
                      height: 10,
                      indent: 8,
                      endIndent: 8,
                      color: colors.outlineVariant.withValues(alpha: .5),
                    ),
                    itemBuilder: (_, i) {
                      final b = strip.books[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: strip.open == null ? null : () => strip.open!(b),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 52,
                                height: 75,
                                child: FittedBox(child: ShelfCover(book: b)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      strip.suggestion
                                          ? b.details.seriesLabel
                                          : '${(i + 1).toString().padLeft(2, "0")}   ·   ${b.readingLabel}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(color: colors.primary),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      b.title,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontFamily: 'ReaderSerif',
                                        fontSize: 16,
                                        height: 1.16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      b.author,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: TextButton.icon(
              onPressed: strip.manage,
              icon: const Icon(Icons.playlist_add_rounded),
              label: const Text('Manage queue'),
            ),
          ),
        ],
      ),
    );
  }
}
